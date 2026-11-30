BEGIN;
INSERT INTO webos_teams.command(kind,command) VALUES ('contracts','contracts.read-book'),('contracts','contracts.edit-book');

-- A binding follows the Files item across renames and fixes the project identity
-- the manager chose. Replacing the file with another book suspends this grant.
CREATE TABLE webos_contracts.shared_book (
    business uuid, project uuid, project_id text NOT NULL,
    PRIMARY KEY(business,project), FOREIGN KEY(business,project) REFERENCES webos_teams.project ON DELETE CASCADE
);
CREATE TABLE webos_contracts.working_copy (
    worker text, item uuid, business uuid NOT NULL, project uuid NOT NULL,
    base_ordinal bigint NOT NULL CHECK(base_ordinal>0),
    request_id uuid NOT NULL, original_name text NOT NULL,
    PRIMARY KEY(worker,item), UNIQUE(worker,request_id),
    FOREIGN KEY(worker,item) REFERENCES webos_files.item,
    FOREIGN KEY(business,project) REFERENCES webos_contracts.shared_book ON DELETE CASCADE
);
-- Each referenced relational snapshot already identifies its Files owner,
-- item and ordinal. A receipt needs only the proposed, base and accepted books.
CREATE TABLE webos_contracts.contribution (
    submitted_book bigint REFERENCES webos_contracts.book,
    base_book bigint REFERENCES webos_contracts.book,
    accepted_book bigint NOT NULL REFERENCES webos_contracts.book,
    PRIMARY KEY(submitted_book,base_book)
);
CREATE UNIQUE INDEX contract_contribution_changed ON webos_contracts.contribution(accepted_book)
    WHERE accepted_book<>base_book;
ALTER TABLE webos_contracts.shared_book ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.working_copy ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.contribution ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_contracts.team_actor(op text) RETURNS text
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE who text:=webos_teams.actor(op);
BEGIN
    PERFORM FROM webos_contracts.book_access a JOIN webos_files.app_preview p USING(subject)
        WHERE a.subject=who AND p.app='contracts' FOR SHARE OF a,p;
    IF NOT FOUND THEN RAISE EXCEPTION 'Team books unavailable' USING ERRCODE='42501'; END IF;
    RETURN who;
END;
$$;

CREATE FUNCTION webos_contracts.share_book(team uuid,names text[],expected text,worker_id text,permission text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('replace'); target uuid; current_file record;
BEGIN
    IF permission IS NULL OR permission NOT IN ('read','edit','none') THEN RAISE EXCEPTION 'Unknown book permission' USING ERRCODE='22023'; END IF;
    PERFORM webos_teams.manager(team);
    PERFORM pg_advisory_xact_lock(4831,0);
    SELECT f.id,f.ordinal,b.project_id INTO STRICT current_file FROM webos_files.file_info(names) f
        JOIN webos_contracts.book b ON (b.owner_subject,b.item,b.ordinal)=(who,f.id,f.ordinal);
    IF expected IS DISTINCT FROM current_file.id::text||'.'||current_file.ordinal::text THEN RAISE EXCEPTION 'Book changed' USING ERRCODE='WF409'; END IF;
    IF permission='none' THEN
        SELECT p.project INTO target FROM webos_teams.project p WHERE (p.business,p.owner_subject,p.item,p.kind)=(team,who,current_file.id,'contracts');
        IF NOT FOUND THEN RETURN NULL; END IF;
        DELETE FROM webos_teams.project_grant g WHERE (g.business,g.project,g.subject)=(team,target,worker_id)
            AND g.command IN ('contracts.read-book','contracts.edit-book');
        RETURN target;
    END IF;
    PERFORM FROM webos_contracts.book_access a JOIN webos_files.app_preview p USING(subject)
        WHERE a.subject=worker_id AND p.app='contracts' FOR SHARE OF a,p;
    IF NOT FOUND THEN RAISE EXCEPTION 'Recipient unavailable' USING ERRCODE='42501'; END IF;
    target:=webos_teams.bind_project(team,names,expected,'contracts');
    INSERT INTO webos_contracts.shared_book VALUES(team,target,current_file.project_id) ON CONFLICT DO NOTHING;
    IF NOT EXISTS(SELECT FROM webos_contracts.shared_book b WHERE (b.business,b.project,b.project_id)=(team,target,current_file.project_id)) THEN
        RAISE EXCEPTION 'Book identity changed' USING ERRCODE='WF409';
    END IF;
    PERFORM webos_teams.set_grant(team,target,worker_id,'contracts.read-book',true);
    PERFORM webos_teams.set_grant(team,target,worker_id,'contracts.edit-book',permission='edit');
    RETURN target;
EXCEPTION WHEN no_data_found THEN RAISE EXCEPTION 'Saved Contracts book required' USING ERRCODE='WF404';
END;
$$;

CREATE VIEW webos_contracts.current_shared AS
SELECT s.business,s.project,p.owner_subject,p.item,f.name,f.ordinal,f.digest,f.size,b.book,b.project_id
FROM webos_contracts.shared_book s JOIN webos_teams.project p USING(business,project)
JOIN webos_files.current_entry f ON (f.subject,f.id)=(p.owner_subject,p.item)
JOIN webos_contracts.book b ON (b.owner_subject,b.item,b.ordinal,b.project_id)=(p.owner_subject,p.item,f.ordinal,s.project_id)
JOIN webos_identity.account a ON a.subject=p.owner_subject AND NOT a.disabled
JOIN webos_contracts.book_access access ON access.subject=p.owner_subject
JOIN webos_files.app_preview preview ON (preview.subject,preview.app)=(p.owner_subject,'contracts')
JOIN webos_teams.enrolled en ON en.subject=p.owner_subject
JOIN webos_teams.member m ON (m.business,m.subject,m.role)=(p.business,p.owner_subject,'manager')
JOIN webos_files.home h ON h.subject=p.owner_subject AND h.enabled AND h.state='ready'
JOIN webos_files.home_permission hp ON hp.subject=h.subject AND hp.operation='read' AND hp.allowed;

CREATE FUNCTION webos_contracts.assigned_book(team uuid,target uuid,op text) RETURNS webos_contracts.current_shared
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE p webos_teams.project; f webos_contracts.current_shared;
BEGIN
    PERFORM webos_contracts.team_actor(op);
    p:=webos_teams.assigned_project(team,target,'contracts','contracts.read-book','read');
    IF op='replace' THEN PERFORM webos_teams.assigned_project(team,target,'contracts','contracts.edit-book','replace'); END IF;
    PERFORM FROM webos_contracts.book_access a JOIN webos_files.app_preview v USING(subject)
        WHERE a.subject=p.owner_subject AND v.app='contracts' FOR SHARE OF a,v;
    IF NOT FOUND THEN RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501'; END IF;
    SELECT * INTO f FROM webos_contracts.current_shared s WHERE (s.business,s.project)=(team,target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501'; END IF;
    RETURN f;
END;
$$;

CREATE FUNCTION webos_contracts.team_books() RETURNS TABLE(business uuid,project uuid,book_name text,permission text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('read');
BEGIN
    RETURN QUERY SELECT s.business,s.project,s.name,CASE WHEN EXISTS(SELECT FROM webos_teams.project_grant e WHERE
        (e.business,e.project,e.subject,e.command)=(s.business,s.project,who,'contracts.edit-book')) THEN 'edit' ELSE 'read' END
        FROM webos_contracts.current_shared s JOIN webos_teams.project_grant g USING(business,project)
        WHERE g.subject=who AND g.command='contracts.read-book' ORDER BY s.name,s.project;
END;
$$;
CREATE FUNCTION webos_contracts.team_grants(team uuid,names text[]) RETURNS TABLE(worker text,permission text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('read'); f record;
BEGIN
    PERFORM webos_teams.manager(team);
    SELECT * INTO STRICT f FROM webos_files.file_info(names);
    RETURN QUERY SELECT g.subject,CASE WHEN bool_or(g.command='contracts.edit-book') THEN 'edit' ELSE 'read' END
        FROM webos_teams.project p JOIN webos_teams.project_grant g USING(business,project)
        WHERE (p.business,p.owner_subject,p.item,p.kind)=(team,who,f.id,'contracts')
        AND g.command IN ('contracts.read-book','contracts.edit-book')
        GROUP BY g.subject HAVING bool_or(g.command='contracts.read-book') ORDER BY g.subject;
END;
$$;

CREATE FUNCTION webos_contracts.take_book(team uuid,target uuid,filename text,request_key uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('create'); f webos_contracts.current_shared; existing webos_contracts.working_copy;
    payload bytea; copy_id uuid;
BEGIN
    IF request_key IS NULL OR filename IS NULL OR length(filename) NOT BETWEEN 1 AND 255 OR
       filename !~* '[.]contractbook$' OR filename ~ '[/[:cntrl:]]' OR strpos(filename,chr(92))>0 THEN
        RAISE EXCEPTION 'A Contracts filename is required' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(4831,0);
    f:=webos_contracts.assigned_book(team,target,'read');
    SELECT * INTO existing FROM webos_contracts.working_copy w WHERE (w.worker,w.request_id)=(who,request_key);
    IF FOUND THEN
        IF (existing.business,existing.project,existing.original_name) IS DISTINCT FROM (team,target,filename) THEN
            RAISE EXCEPTION 'Copy request changed' USING ERRCODE='WF409'; END IF;
        RETURN existing.item;
    END IF;
    SELECT c.bytes INTO STRICT payload FROM webos_files.content c WHERE c.digest=f.digest;
    SELECT a.id INTO STRICT copy_id FROM webos_files.accept_file(ARRAY[filename],NULL,payload,f.digest,NULL) a;
    INSERT INTO webos_contracts.working_copy VALUES(who,copy_id,team,target,f.ordinal,request_key,filename);
    RETURN copy_id;
END;
$$;

CREATE FUNCTION webos_contracts.copy_state(names text[]) RETURNS TABLE(business uuid,project uuid,base_revision text,permission text,book_name text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('read'); local_file record;
BEGIN
    SELECT * INTO STRICT local_file FROM webos_files.file_info(names);
    RETURN QUERY SELECT w.business,w.project,p.item::text||'.'||w.base_ordinal,t.permission,t.book_name
        FROM webos_contracts.working_copy w JOIN webos_teams.project p USING(business,project)
        JOIN webos_contracts.team_books() t USING(business,project) WHERE (w.worker,w.item)=(who,local_file.id);
END;
$$;

CREATE FUNCTION webos_contracts.submit_book(team uuid,target uuid,names text[],expected_local text,expected_base text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('replace'); f webos_contracts.current_shared; local_file record;
    copy webos_contracts.working_copy; prior record; accepted bigint; accepted_book_id bigint;
BEGIN
    PERFORM pg_advisory_xact_lock(4831,0);
    f:=webos_contracts.assigned_book(team,target,'replace');
    SELECT e.*,b.project_id,b.book INTO STRICT local_file FROM webos_files.file_info(names) e JOIN webos_contracts.book b ON
        (b.owner_subject,b.item,b.ordinal)=(who,e.id,e.ordinal);
    SELECT * INTO copy FROM webos_contracts.working_copy w WHERE (w.worker,w.item,w.business,w.project)=(who,local_file.id,team,target) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Expected your working copy' USING ERRCODE='42501'; END IF;
    IF expected_local IS DISTINCT FROM local_file.id::text||'.'||local_file.ordinal::text OR local_file.project_id<>f.project_id THEN
        RAISE EXCEPTION 'Local book changed' USING ERRCODE='WF409'; END IF;
    SELECT accepted_snapshot.ordinal INTO prior FROM webos_contracts.contribution c
        JOIN webos_contracts.book base ON base.book=c.base_book
        JOIN webos_contracts.book accepted_snapshot ON accepted_snapshot.book=c.accepted_book
        WHERE c.submitted_book=local_file.book AND (base.owner_subject,base.item)=(f.owner_subject,f.item)
        AND expected_base=base.item::text||'.'||base.ordinal::text;
    IF FOUND THEN RETURN f.item::text||'.'||prior.ordinal; END IF;
    IF expected_base IS DISTINCT FROM f.item::text||'.'||copy.base_ordinal::text OR f.ordinal<>copy.base_ordinal THEN
        RAISE EXCEPTION 'The shared book changed. Keep your working copy.' USING ERRCODE='WF409'; END IF;
    accepted:=f.ordinal;
    IF f.digest<>local_file.digest THEN
        PERFORM webos_files.check_quota(f.owner_subject,local_file.size-f.size,0);
        accepted:=f.ordinal+1;
        INSERT INTO webos_files.revision VALUES(f.owner_subject,f.item,accepted,local_file.digest,who,clock_timestamp());
    END IF;
    SELECT b.book INTO STRICT accepted_book_id FROM webos_contracts.book b
        WHERE (b.owner_subject,b.item,b.ordinal)=(f.owner_subject,f.item,accepted);
    INSERT INTO webos_contracts.contribution VALUES(local_file.book,f.book,accepted_book_id);
    UPDATE webos_contracts.working_copy w SET base_ordinal=accepted WHERE (w.worker,w.item)=(who,local_file.id);
    RETURN f.item::text||'.'||accepted::text;
EXCEPTION WHEN no_data_found THEN RAISE EXCEPTION 'Expected an editable Contracts file' USING ERRCODE='WF404';
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_contracts FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA webos_contracts FROM PUBLIC;
COMMIT;
