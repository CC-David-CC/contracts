BEGIN;

-- Lease review could pin an opaque Files revision before the book codec
-- existed. Classify it using the app's existing normalized identities.
INSERT INTO webos_files.versioned_item(subject,id)
SELECT DISTINCT owner_subject,item FROM webos_contracts.source_title
ON CONFLICT DO NOTHING;

INSERT INTO webos_files.preview_item(subject,id,app)
SELECT DISTINCT r.subject,r.id,'contracts'
FROM webos_files.revision r
WHERE r.codec IS NULL AND (
    EXISTS(SELECT FROM webos_contracts.book b WHERE (b.owner_subject,b.item,b.ordinal)=(r.subject,r.id,r.ordinal))
    OR EXISTS(SELECT FROM webos_contracts.source_title t
              WHERE (t.owner_subject,t.item,t.ordinal)=(r.subject,r.id,r.ordinal))
)
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION webos_contracts.import_book(owner_id text,file_id uuid,version_number bigint) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE raw text:=convert_from(webos_files.revision_bytes(owner_id,file_id,version_number),'UTF8');
BEGIN
    IF NOT (raw IS JSON OBJECT WITH UNIQUE KEYS) THEN
        RAISE EXCEPTION 'Expected unique JSON object keys' USING ERRCODE='22023';
    END IF;
    PERFORM webos_contracts.load_book(owner_id,file_id,version_number,raw::jsonb);
    INSERT INTO webos_files.preview_item VALUES(owner_id,file_id,'contracts') ON CONFLICT DO NOTHING;
EXCEPTION WHEN data_exception THEN
    RAISE EXCEPTION 'Invalid Contracts book' USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_contracts.tag_review_source() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    INSERT INTO webos_files.versioned_item VALUES(NEW.owner_subject,NEW.item) ON CONFLICT DO NOTHING;
    INSERT INTO webos_files.preview_item VALUES(NEW.owner_subject,NEW.item,'contracts') ON CONFLICT DO NOTHING;
    RETURN NEW;
END;
$$;
CREATE TRIGGER tag_contract_review_source AFTER INSERT ON webos_contracts.source_title
FOR EACH ROW EXECUTE FUNCTION webos_contracts.tag_review_source();

CREATE INDEX contract_contribution_base_idx ON webos_contracts.contribution(base_book);
CREATE VIEW webos_contracts.receipt_editions AS
    SELECT o.owner_subject AS subject,o.item,o.ordinal FROM webos_contracts.offer o
    UNION ALL
    SELECT b.owner_subject,b.item,b.ordinal FROM webos_contracts.book b
    WHERE EXISTS(SELECT FROM webos_contracts.contribution c WHERE c.submitted_book=b.book)
       OR EXISTS(SELECT FROM webos_contracts.contribution c WHERE c.base_book=b.book)
       OR EXISTS(SELECT FROM webos_contracts.contribution c WHERE c.accepted_book=b.book AND c.accepted_book<>c.base_book);

CREATE FUNCTION webos_contracts.purge_books(books bigint[]) RETURNS text[]
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE digests text[];
BEGIN
    SELECT array_agg(DISTINCT digest) INTO digests FROM webos_contracts.attachment WHERE book=ANY(books);
    DELETE FROM webos_contracts.recurrence WHERE book=ANY(books);
    DELETE FROM webos_contracts.completion WHERE book=ANY(books);
    DELETE FROM webos_contracts.obligation WHERE book=ANY(books);
    DELETE FROM webos_contracts.term WHERE book=ANY(books);
    DELETE FROM webos_contracts.renewal WHERE book=ANY(books);
    DELETE FROM webos_contracts.tag WHERE book=ANY(books);
    DELETE FROM webos_contracts.attachment WHERE book=ANY(books);
    DELETE FROM webos_contracts.contract WHERE book=ANY(books);
    DELETE FROM webos_contracts.contact WHERE book=ANY(books);
    DELETE FROM webos_contracts.location WHERE book=ANY(books);
    DELETE FROM webos_contracts.exchange_rate WHERE book=ANY(books);
    DELETE FROM webos_contracts.book WHERE book=ANY(books);
    RETURN digests;
END;
$$;

CREATE FUNCTION webos_contracts.purge_private_project(who text,file_id uuid) RETURNS text[]
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    DELETE FROM webos_contracts.working_copy WHERE (worker,item)=(who,file_id);
    RETURN webos_contracts.purge_books(ARRAY(
        SELECT book FROM webos_contracts.book WHERE (owner_subject,item)=(who,file_id)
    ));
END;
$$;

CREATE FUNCTION webos_contracts.purge_unreferenced_editions(who text,file_id uuid,protected bigint[])
RETURNS TABLE(ordinals bigint[],attachments text[],pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE books bigint[];
BEGIN
    SELECT array_agg(r.ordinal) FILTER (WHERE b.book IS NOT NULL OR r.codec IS NULL),
           array_agg(b.book) FILTER (WHERE b.book IS NOT NULL),
           coalesce(bool_or(r.codec IS NOT NULL AND b.book IS NULL),false)
    INTO ordinals,books,pending
    FROM webos_files.revision r LEFT JOIN webos_contracts.book b
        ON (b.owner_subject,b.item,b.ordinal)=(r.subject,r.id,r.ordinal)
    WHERE (r.subject,r.id)=(who,file_id) AND NOT r.ordinal=ANY(protected);
    DELETE FROM webos_contracts.working_copy WHERE (worker,item)=(who,file_id);
    attachments:=webos_contracts.purge_books(books);
    RETURN NEXT;
END;
$$;

REVOKE ALL ON webos_contracts.receipt_editions FROM PUBLIC;
REVOKE ALL ON FUNCTION webos_contracts.tag_review_source(),webos_contracts.purge_books(bigint[]),
    webos_contracts.purge_private_project(text,uuid),webos_contracts.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function,receipt_editions,capture_full_project)
VALUES('contracts','webos_contracts','purge_private_project','purge_unreferenced_editions','webos_contracts.receipt_editions',false);

-- Contracts has its own book identity and read command. Check them before
-- creating a Files reference so a withdrawn share cannot retain a draft.
CREATE FUNCTION webos_contracts.capture_retired_team_books() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF NOT EXISTS(SELECT FROM webos_ledger.retired r WHERE r.subject=NEW.subject) THEN
        RETURN NULL;
    END IF;
    PERFORM pg_advisory_xact_lock(4831,0);
    INSERT INTO webos_teams.retired_project(business,project,revision,title,catalog)
    SELECT s.business,s.project,webos_exchange.reference(s.owner_subject,s.item,s.ordinal),s.name,s.catalog
    FROM webos_contracts.current_shared s
    WHERE s.owner_subject=NEW.subject AND EXISTS(
        SELECT FROM webos_teams.project_grant g JOIN webos_teams.member m USING(business,subject)
        WHERE (g.business,g.project,g.command)=(s.business,s.project,'contracts.read-book')
          AND g.subject<>NEW.subject AND webos_teams.available_to(g.subject)
          AND webos_contracts.book_available_to(g.subject)
    )
    ORDER BY s.business,s.project
    ON CONFLICT (business,project) DO NOTHING;
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION webos_contracts.capture_retired_team_books() FROM PUBLIC;
CREATE TRIGGER capture_retired_contract_books AFTER INSERT ON webos_management.am_retiring
FOR EACH ROW EXECUTE FUNCTION webos_contracts.capture_retired_team_books();

COMMIT;
