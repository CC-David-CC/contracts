BEGIN;

-- A registered release also admits users through the legacy book and lease
-- review gates. Explicit grants still apply while the app is in preview.
CREATE FUNCTION webos_contracts.book_available_to(owner_id text) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF webos_files.app_released_to('contracts',owner_id) THEN RETURN true; END IF;
    PERFORM FROM webos_contracts.book_access WHERE subject=owner_id FOR SHARE;
    RETURN FOUND;
END;
$$;

CREATE FUNCTION webos_contracts.review_available_to(recipient_id text) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF webos_files.app_released_to('contracts',recipient_id) THEN RETURN true; END IF;
    PERFORM FROM webos_contracts.review_access r JOIN webos_identity.account a USING(subject)
        WHERE r.subject=recipient_id AND NOT a.disabled FOR SHARE OF a,r;
    RETURN FOUND;
END;
$$;

REVOKE ALL ON FUNCTION webos_contracts.book_available_to(text),webos_contracts.review_available_to(text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION webos_contracts.actor() RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_files.actor_for('read');
BEGIN
    IF NOT webos_contracts.review_available_to(actor) THEN
        RAISE EXCEPTION 'Lease review access required' USING ERRCODE='42501';
    END IF;
    RETURN actor;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.require_book_access(owner_id text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF NOT webos_contracts.book_available_to(owner_id) THEN
        RAISE EXCEPTION 'Contracts project unavailable' USING ERRCODE='42501';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.adopt_book_name() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE version_number bigint;
BEGIN
    IF lower(NEW.name) NOT LIKE '%.contractbook' THEN RETURN NEW; END IF;
    IF NOT webos_contracts.book_available_to(NEW.subject) THEN RETURN NEW; END IF;
    SELECT max(ordinal) INTO version_number FROM webos_files.revision WHERE subject=NEW.subject AND id=NEW.id;
    IF version_number IS NOT NULL AND NOT EXISTS(SELECT FROM webos_contracts.book WHERE (owner_subject,item,ordinal)=(NEW.subject,NEW.id,version_number)) THEN
        PERFORM webos_contracts.import_book(NEW.subject,NEW.id,version_number);
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.capture_book() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE tracked boolean;
BEGIN
    IF NEW.codec='contracts/1-json-1' THEN
        IF NOT EXISTS(SELECT FROM webos_contracts.book b
                      WHERE (b.owner_subject,b.item,b.ordinal)=(NEW.subject,NEW.id,NEW.ordinal)) THEN
            RAISE EXCEPTION 'Generated Contracts model missing' USING ERRCODE='22023';
        END IF;
        RETURN NEW;
    END IF;
    SELECT EXISTS(SELECT FROM webos_contracts.book WHERE owner_subject=NEW.subject AND item=NEW.id) INTO tracked;
    IF NOT tracked AND NOT EXISTS(SELECT FROM webos_files.location WHERE subject=NEW.subject AND id=NEW.id AND lower(name) LIKE '%.contractbook') THEN
        RETURN NEW;
    END IF;
    IF NEW.codec IS NOT NULL THEN
        RAISE EXCEPTION 'File belongs to another registered project format' USING ERRCODE='22023';
    END IF;
    IF webos_contracts.book_available_to(NEW.subject) THEN
        PERFORM webos_contracts.import_book(NEW.subject,NEW.id,NEW.ordinal);
    ELSIF tracked THEN RAISE EXCEPTION 'Contracts project unavailable' USING ERRCODE='42501'; END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.open_book(names text[],file_id uuid,wanted bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_files.actor_for('read'); snap bigint; e record;
BEGIN
    SELECT book INTO snap FROM webos_contracts.book WHERE (owner_subject,item,ordinal)=(who,file_id,wanted);
    IF NOT FOUND THEN RETURN NULL; END IF;
    PERFORM webos_contracts.require_book_access(who);
    SELECT * INTO STRICT e FROM webos_files.file_info(names);
    IF (e.id,e.ordinal) IS DISTINCT FROM (file_id,wanted) THEN RAISE EXCEPTION 'File revision changed' USING ERRCODE='WF409'; END IF;
    RETURN webos_contracts.export_book(snap)::text;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.offer_from_book(names text[], project_key uuid, expected text,
    contract_id text, document_id text, recipient_id text, prior_edition integer, pdf_sha text)
RETURNS TABLE(agreement_id uuid, edition integer)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE actor text := webos_contracts.actor(); entry record; book jsonb; contract jsonb; attachment jsonb;
    payload bytea; thread_id uuid; latest webos_contracts.offer; prefix text; encoded text; lease_title text;
BEGIN
    IF contract_id IS NULL OR contract_id !~ '^[A-Za-z0-9_-]{1,64}$' OR document_id IS NULL OR document_id !~ '^[A-Za-z0-9_-]{1,64}$'
        OR prior_edition IS NULL OR prior_edition<0 OR recipient_id IS NULL OR recipient_id=actor
        OR pdf_sha IS NULL OR pdf_sha !~ '^[a-f0-9]{64}$' OR expected IS NULL
        OR (names IS NULL)=(project_key IS NULL)
        OR (names IS NOT NULL AND (array_length(names,1) IS NULL OR lower(names[cardinality(names)]) NOT LIKE '%.contractbook'))
    THEN RAISE EXCEPTION 'Expected an addressed saved lease' USING ERRCODE='22023'; END IF;
    IF NOT webos_files.permits('create') THEN RAISE EXCEPTION 'Create permission required' USING ERRCODE='42501'; END IF;
    IF project_key IS NOT NULL THEN
        PERFORM webos_files.require_app_project('contracts/1-json-1','read');
    END IF;
    IF NOT webos_contracts.review_available_to(recipient_id) THEN
        RAISE EXCEPTION 'Recipient unavailable' USING ERRCODE='42501';
    END IF;
    PERFORM pg_advisory_xact_lock(4831,0);
    IF project_key IS NULL THEN
        SELECT f.id,f.ordinal,f.size INTO STRICT entry FROM webos_files.file_info(names) f;
    ELSE
        SELECT p.id,p.ordinal,p.size INTO entry FROM webos_files.current_app_project p
        WHERE (p.subject,p.id,p.codec)=(actor,project_key,'contracts/1-json-1');
        IF NOT FOUND THEN RAISE EXCEPTION 'Project unavailable' USING ERRCODE='WF404'; END IF;
    END IF;
    IF expected IS DISTINCT FROM entry.id::text||'.'||entry.ordinal::text THEN
        RAISE EXCEPTION 'Saved project changed' USING ERRCODE='WF409'; END IF;

    prefix := 'contract-manager/docs/'||contract_id||'/';
    IF project_key IS NOT NULL THEN
        -- Read just this attachment and the lease title from the accepted edition.
        SELECT c.title,content.bytes INTO STRICT lease_title,payload
        FROM webos_contracts.book b
        JOIN webos_contracts.contract c USING(book)
        JOIN webos_contracts.attachment a ON (a.book,a.contract)=(c.book,c.id)
        JOIN webos_files.content content ON content.digest=a.digest
        WHERE (b.owner_subject,b.item,b.ordinal)=(actor,entry.id,entry.ordinal)
            AND (c.id,a.id)=(contract_id,document_id) AND c.kind='lease'
            AND c.attrs->>'deletedAt' IS NULL AND a.attrs->>'deletedAt' IS NULL
            AND starts_with(a.path,prefix) AND substring(a.path FROM length(prefix)+1) ~* '^[^/\\[:cntrl:]]+\.pdf$'
            AND octet_length(content.bytes)<=16777216;
    ELSE
        -- A historical Files revision can still be an opaque Contracts backup.
        IF entry.size>33554432 THEN RAISE EXCEPTION 'Review source exceeds 32 MiB' USING ERRCODE='22023'; END IF;
        book:=convert_from(webos_files.revision_bytes(actor,entry.id,entry.ordinal),'UTF8')::jsonb;
        IF (book->'app',book->'version',book#>'{backup,app}',book#>'{backup,version}') IS DISTINCT FROM
            ('"contracts"'::jsonb,'1'::jsonb,'"contract-manager"'::jsonb,'1'::jsonb) THEN
            RAISE EXCEPTION 'Contracts book required' USING ERRCODE='22023'; END IF;
        SELECT row INTO STRICT contract FROM jsonb_array_elements(book#>'{backup,contracts}') row WHERE row->>'id'=contract_id;
        SELECT row INTO STRICT attachment FROM jsonb_array_elements(contract->'documents') row WHERE row->>'id'=document_id;
        IF (contract->>'type') IS DISTINCT FROM 'lease' OR (contract->>'deletedAt') IS NOT NULL OR (attachment->>'deletedAt') IS NOT NULL
            OR jsonb_typeof(contract->'title') IS DISTINCT FROM 'string'
            OR NOT starts_with(coalesce(attachment->>'path',''),prefix)
            OR substring(attachment->>'path' FROM length(prefix)+1) !~* '^[^/\\[:cntrl:]]+\.pdf$'
        THEN RAISE EXCEPTION 'Choose an active lease and PDF' USING ERRCODE='22023'; END IF;
        IF jsonb_typeof(book->'files'->(attachment->>'path')) IS DISTINCT FROM 'string' THEN
            RAISE EXCEPTION 'Missing attachment bytes' USING ERRCODE='22023'; END IF;
        encoded := book->'files'->>(attachment->>'path');
        payload := decode(encoded,'base64');
        IF encoded<>replace(encode(payload,'base64'),chr(10),'') OR (attachment->'size') IS DISTINCT FROM to_jsonb(length(payload))
        THEN RAISE EXCEPTION 'PDF bytes differ' USING ERRCODE='22023'; END IF;
        lease_title := contract->>'title';
    END IF;
    IF lease_title IS NULL OR length(btrim(lease_title)) NOT BETWEEN 1 AND 1024
        OR length(payload)>16777216 OR substring(payload FROM 1 FOR 5)<>decode('255044462d','hex')
        OR encode(sha256(payload),'hex')<>pdf_sha THEN RAISE EXCEPTION 'Invalid lease PDF or digest' USING ERRCODE='22023'; END IF;

    INSERT INTO webos_contracts.agreement(owner_subject,item,contract_key,recipient) VALUES(actor,entry.id,contract_id,recipient_id) ON CONFLICT DO NOTHING;
    SELECT id INTO STRICT thread_id FROM webos_contracts.agreement
        WHERE (owner_subject,item,contract_key,recipient)=(actor,entry.id,contract_id,recipient_id) FOR UPDATE;
    SELECT o.* INTO latest FROM webos_contracts.offer o
        WHERE (o.owner_subject,o.item,o.contract_key,o.recipient)=(actor,entry.id,contract_id,recipient_id) ORDER BY o.edition DESC LIMIT 1;
    IF latest.edition=prior_edition+1 AND (latest.ordinal,latest.document_key)=(entry.ordinal,document_id) THEN
        RETURN QUERY SELECT thread_id,latest.edition; RETURN; END IF;
    IF coalesce(latest.edition,0)<>prior_edition OR entry.ordinal<=latest.ordinal THEN
        RAISE EXCEPTION 'Review changed or document already offered' USING ERRCODE='WF409'; END IF;
    INSERT INTO webos_files.content(bytes) VALUES(payload) ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.source_title VALUES(actor,entry.id,entry.ordinal,contract_id,lease_title) ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.source_document VALUES(actor,entry.id,entry.ordinal,contract_id,document_id,pdf_sha) ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.offer(owner_subject,item,contract_key,recipient,edition,ordinal,document_key)
        VALUES(actor,entry.id,contract_id,recipient_id,prior_edition+1,entry.ordinal,document_id);
    RETURN QUERY SELECT thread_id,prior_edition+1;
EXCEPTION WHEN no_data_found OR too_many_rows OR invalid_text_representation OR invalid_parameter_value OR character_not_in_repertoire THEN
    RAISE EXCEPTION 'Invalid lease source or attachment' USING ERRCODE='22023';
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.team_actor(op text) RETURNS text
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE who text:=webos_teams.actor(op);
BEGIN
    IF NOT webos_files.preview_available('contracts') OR NOT webos_contracts.book_available_to(who) THEN
        RAISE EXCEPTION 'Team books unavailable' USING ERRCODE='42501';
    END IF;
    RETURN who;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.assigned_book(team uuid,target uuid,op text) RETURNS webos_contracts.current_shared
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE p webos_teams.project; f webos_contracts.current_shared;
BEGIN
    PERFORM webos_contracts.team_actor(op);
    p:=webos_teams.assigned_project(team,target,'contracts','contracts.read-book','read');
    IF op='replace' THEN PERFORM webos_teams.assigned_project(team,target,'contracts','contracts.edit-book','replace'); END IF;
    IF NOT webos_files.app_available_to('contracts',p.owner_subject) OR NOT webos_contracts.book_available_to(p.owner_subject) THEN
        RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501';
    END IF;
    SELECT * INTO f FROM webos_contracts.current_shared s WHERE (s.business,s.project)=(team,target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501'; END IF;
    RETURN f;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.share_team_book(team uuid,names text[],catalog_id uuid,expected text,
    worker_id text,permission text) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('replace'); target uuid; f record;
BEGIN
    IF permission IS NULL OR permission NOT IN ('read','edit','none') THEN RAISE EXCEPTION 'Unknown book permission' USING ERRCODE='22023'; END IF;
    PERFORM webos_teams.manager(team);
    PERFORM pg_advisory_xact_lock(4831,0);
    SELECT * INTO STRICT f FROM webos_contracts.own_team_book(who,names,catalog_id);
    IF expected IS DISTINCT FROM f.id::text||'.'||f.ordinal::text THEN RAISE EXCEPTION 'Book changed' USING ERRCODE='WF409'; END IF;
    IF permission='none' THEN
        SELECT p.project INTO target FROM webos_teams.project p WHERE (p.business,p.owner_subject,p.item,p.kind)=(team,who,f.id,'contracts');
        IF NOT FOUND THEN RETURN NULL; END IF;
        DELETE FROM webos_teams.project_grant g WHERE (g.business,g.project,g.subject)=(team,target,worker_id)
            AND g.command IN ('contracts.read-book','contracts.edit-book');
        RETURN target;
    END IF;
    IF NOT webos_files.app_available_to('contracts',worker_id) OR NOT webos_contracts.book_available_to(worker_id) THEN
        RAISE EXCEPTION 'Recipient unavailable' USING ERRCODE='42501';
    END IF;
    IF catalog_id IS NULL THEN
        target:=webos_teams.bind_project(team,names,expected,'contracts');
    ELSE
        target:=webos_teams.bind_app_project(team,catalog_id,expected,'contracts/1-json-1');
    END IF;
    INSERT INTO webos_contracts.shared_book VALUES(team,target,f.project_id) ON CONFLICT DO NOTHING;
    IF NOT EXISTS(SELECT FROM webos_contracts.shared_book b WHERE (b.business,b.project,b.project_id)=(team,target,f.project_id)) THEN
        RAISE EXCEPTION 'Book identity changed' USING ERRCODE='WF409'; END IF;
    PERFORM webos_teams.set_grant(team,target,worker_id,'contracts.read-book',true);
    PERFORM webos_teams.set_grant(team,target,worker_id,'contracts.edit-book',permission='edit');
    RETURN target;
EXCEPTION WHEN no_data_found THEN RAISE EXCEPTION 'Saved Contracts book required' USING ERRCODE='WF404';
END;
$$;

CREATE OR REPLACE VIEW webos_contracts.current_shared AS
SELECT s.business,s.project,p.owner_subject,p.item,f.name,f.ordinal,f.digest,f.size,b.book,b.project_id,f.catalog
FROM webos_contracts.shared_book s JOIN webos_teams.project p USING(business,project)
JOIN (
    SELECT subject,id,name,ordinal,digest,size,false AS catalog FROM webos_files.current_entry
    UNION ALL
    SELECT subject,id,title,ordinal,digest,size,true FROM webos_files.current_app_project
      WHERE codec='contracts/1-json-1'
) f ON (f.subject,f.id)=(p.owner_subject,p.item)
JOIN webos_contracts.book b ON (b.owner_subject,b.item,b.ordinal,b.project_id)=(p.owner_subject,p.item,f.ordinal,s.project_id)
JOIN webos_identity.account a ON a.subject=p.owner_subject AND NOT a.disabled
LEFT JOIN webos_contracts.book_access access ON access.subject=p.owner_subject
LEFT JOIN webos_files.app_preview preview ON (preview.subject,preview.app)=(p.owner_subject,'contracts')
LEFT JOIN webos_files.released_app published ON published.app='contracts'
LEFT JOIN webos_teams.enrolled en ON en.subject=p.owner_subject
LEFT JOIN webos_teams.registered_access registry ON registry.enabled
JOIN webos_teams.member m ON (m.business,m.subject,m.role)=(p.business,p.owner_subject,'manager')
JOIN webos_files.home h ON h.subject=p.owner_subject AND h.enabled AND h.state='ready'
JOIN webos_files.home_permission hp ON hp.subject=h.subject AND hp.operation='read' AND hp.allowed
WHERE (published.app IS NOT NULL OR (access.subject IS NOT NULL AND preview.subject IS NOT NULL))
  AND (registry.enabled IS TRUE OR en.subject IS NOT NULL);

COMMIT;
