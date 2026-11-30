BEGIN;
CREATE SCHEMA webos_contracts;
CREATE TABLE webos_contracts.review_access (
    subject text PRIMARY KEY REFERENCES webos_identity.subject
);
-- A source follows its Files identity through a rename. Save As creates a new source.
CREATE TABLE webos_contracts.source_title (
    owner_subject text, item uuid, ordinal bigint, contract_key text, title text NOT NULL,
    PRIMARY KEY(owner_subject,item,ordinal,contract_key),
    FOREIGN KEY(owner_subject,item,ordinal) REFERENCES webos_files.revision
);
CREATE TABLE webos_contracts.source_document (
    owner_subject text, item uuid, ordinal bigint, contract_key text, document_key text, digest text NOT NULL REFERENCES webos_files.content,
    PRIMARY KEY(owner_subject,item,ordinal,contract_key,document_key),
    FOREIGN KEY(owner_subject,item,ordinal,contract_key) REFERENCES webos_contracts.source_title
);
CREATE TABLE webos_contracts.agreement (
    owner_subject text, item uuid, contract_key text, recipient text REFERENCES webos_identity.subject,
    id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(), PRIMARY KEY(owner_subject,item,contract_key,recipient),
    FOREIGN KEY(owner_subject,item) REFERENCES webos_files.item, CHECK(owner_subject<>recipient)
);
CREATE TABLE webos_contracts.offer (
    owner_subject text, item uuid, contract_key text, recipient text, edition integer CHECK(edition>0),
    ordinal bigint NOT NULL, document_key text NOT NULL, issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(owner_subject,item,contract_key,recipient,edition), UNIQUE(owner_subject,item,contract_key,recipient,ordinal,document_key),
    FOREIGN KEY(owner_subject,item,contract_key,recipient) REFERENCES webos_contracts.agreement,
    FOREIGN KEY(owner_subject,item,ordinal,contract_key,document_key) REFERENCES webos_contracts.source_document
);
CREATE TABLE webos_contracts.decision (
    owner_subject text, item uuid, contract_key text, recipient text, edition integer, party text CHECK(party IN ('landlord','tenant')),
    intent text NOT NULL CHECK(intent IN ('approve','decline')), decided_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(owner_subject,item,contract_key,recipient,edition,party),
    FOREIGN KEY(owner_subject,item,contract_key,recipient,edition) REFERENCES webos_contracts.offer
);
ALTER TABLE webos_contracts.review_access ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.source_title ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.source_document ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.agreement ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.offer ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_contracts.decision ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_contracts.actor() RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_files.actor_for('read');
BEGIN
    PERFORM FROM webos_contracts.review_access WHERE subject=actor FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Lease review access required' USING ERRCODE='42501'; END IF;
    RETURN actor;
END;
$$;

-- Record the exact agreement in the caller's accepted file. The recipient receives only the selected PDF.
CREATE FUNCTION webos_contracts.offer_lease(names text[], expected text, contract_id text, document_id text,
    recipient_id text, prior_edition integer, pdf_sha text) RETURNS TABLE(agreement_id uuid, edition integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_contracts.actor(); entry record; book jsonb; contract jsonb; attachment jsonb;
    payload bytea; thread_id uuid; latest webos_contracts.offer; prefix text; encoded text;
BEGIN
    IF contract_id IS NULL OR contract_id !~ '^[A-Za-z0-9_-]{1,64}$' OR document_id IS NULL OR document_id !~ '^[A-Za-z0-9_-]{1,64}$'
        OR prior_edition IS NULL OR prior_edition<0 OR recipient_id IS NULL OR recipient_id=actor
        OR pdf_sha IS NULL OR pdf_sha !~ '^[a-f0-9]{64}$' OR expected IS NULL
        OR array_length(names,1) IS NULL OR lower(names[cardinality(names)]) NOT LIKE '%.contractbook'
    THEN RAISE EXCEPTION 'Expected an addressed saved lease' USING ERRCODE='22023'; END IF;
    IF NOT webos_files.permits('create') THEN RAISE EXCEPTION 'Create permission required' USING ERRCODE='42501'; END IF;
    PERFORM FROM webos_contracts.review_access r JOIN webos_identity.account a USING(subject)
        WHERE r.subject=recipient_id AND NOT a.disabled FOR SHARE OF a,r;
    IF NOT FOUND THEN RAISE EXCEPTION 'Recipient unavailable' USING ERRCODE='42501'; END IF;
    PERFORM pg_advisory_xact_lock(4831,0);
    SELECT * INTO STRICT entry FROM webos_files.file_info(names);
    IF expected IS DISTINCT FROM entry.id::text||'.'||entry.ordinal::text THEN
        RAISE EXCEPTION 'Saved project changed' USING ERRCODE='WF409'; END IF;
    -- Limit bulk decoding for this synchronous human review operation.
    IF entry.size>33554432 THEN RAISE EXCEPTION 'Review source exceeds 32 MiB' USING ERRCODE='22023'; END IF;
    SELECT convert_from(c.bytes,'UTF8')::jsonb INTO STRICT book FROM webos_files.content c WHERE c.digest=entry.digest;
    IF (book->'app',book->'version',book#>'{backup,app}',book#>'{backup,version}') IS DISTINCT FROM
        ('"contracts"'::jsonb,'1'::jsonb,'"contract-manager"'::jsonb,'1'::jsonb) THEN
        RAISE EXCEPTION 'Contracts book required' USING ERRCODE='22023'; END IF;
    SELECT row INTO STRICT contract FROM jsonb_array_elements(book#>'{backup,contracts}') row WHERE row->>'id'=contract_id;
    SELECT row INTO STRICT attachment FROM jsonb_array_elements(contract->'documents') row WHERE row->>'id'=document_id;
    prefix := 'contract-manager/docs/'||contract_id||'/';
    IF (contract->>'type') IS DISTINCT FROM 'lease' OR (contract->>'deletedAt') IS NOT NULL OR (attachment->>'deletedAt') IS NOT NULL
        OR jsonb_typeof(contract->'title') IS DISTINCT FROM 'string' OR length(btrim(contract->>'title')) NOT BETWEEN 1 AND 1024
        OR NOT starts_with(coalesce(attachment->>'path',''),prefix)
        OR substring(attachment->>'path' FROM length(prefix)+1) !~* '^[^/\\[:cntrl:]]+\.pdf$'
    THEN RAISE EXCEPTION 'Choose an active lease and PDF' USING ERRCODE='22023'; END IF;
    IF jsonb_typeof(book->'files'->(attachment->>'path')) IS DISTINCT FROM 'string' THEN
        RAISE EXCEPTION 'Missing attachment bytes' USING ERRCODE='22023'; END IF;
    encoded := book->'files'->>(attachment->>'path');
    payload := decode(encoded,'base64');
    IF length(payload)>16777216 OR substring(payload FROM 1 FOR 5)<>decode('255044462d','hex')
        OR encoded<>replace(encode(payload,'base64'),chr(10),'') OR (attachment->'size') IS DISTINCT FROM to_jsonb(length(payload))
        OR encode(sha256(payload),'hex')<>pdf_sha THEN RAISE EXCEPTION 'PDF bytes differ' USING ERRCODE='22023'; END IF;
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
    INSERT INTO webos_contracts.source_title VALUES(actor,entry.id,entry.ordinal,contract_id,contract->>'title') ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.source_document VALUES(actor,entry.id,entry.ordinal,contract_id,document_id,pdf_sha) ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.offer(owner_subject,item,contract_key,recipient,edition,ordinal,document_key)
        VALUES(actor,entry.id,contract_id,recipient_id,prior_edition+1,entry.ordinal,document_id);
    RETURN QUERY SELECT thread_id,prior_edition+1;
EXCEPTION WHEN no_data_found OR too_many_rows OR invalid_text_representation OR invalid_parameter_value OR character_not_in_repertoire THEN
    RAISE EXCEPTION 'Invalid lease source or attachment' USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_contracts.decide_lease(thread_id uuid, wanted integer, accepted_file text, pdf_sha text, choice text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_contracts.actor(); current_offer record; previous text; signer text;
BEGIN
    IF choice IS NULL OR choice NOT IN ('approve','decline') THEN RAISE EXCEPTION 'Decision required' USING ERRCODE='22023'; END IF;
    PERFORM FROM webos_contracts.agreement a
        WHERE a.id=thread_id AND actor IN (a.owner_subject,a.recipient) FOR UPDATE OF a;
    IF NOT FOUND THEN RAISE EXCEPTION 'Review unavailable' USING ERRCODE='42501'; END IF;
    SELECT o.*,d.digest INTO STRICT current_offer
        FROM webos_contracts.agreement a JOIN webos_contracts.offer o USING(owner_subject,item,contract_key,recipient)
        JOIN webos_contracts.source_document d USING(owner_subject,item,contract_key,ordinal,document_key)
        WHERE a.id=thread_id ORDER BY o.edition DESC LIMIT 1;
    IF (current_offer.edition,current_offer.item::text||'.'||current_offer.ordinal::text,current_offer.digest)
        IS DISTINCT FROM (wanted,accepted_file,pdf_sha) THEN RAISE EXCEPTION 'Review revision changed' USING ERRCODE='WF409'; END IF;
    signer := CASE WHEN current_offer.owner_subject=actor THEN 'landlord' ELSE 'tenant' END;
    SELECT v.intent INTO previous FROM webos_contracts.decision v
        WHERE (v.owner_subject,v.item,v.contract_key,v.recipient,v.edition,v.party)=(current_offer.owner_subject,current_offer.item,current_offer.contract_key,current_offer.recipient,wanted,signer);
    IF previous=choice THEN RETURN; END IF;
    IF previous IS NOT NULL OR EXISTS(SELECT FROM webos_contracts.decision v
        WHERE (v.owner_subject,v.item,v.contract_key,v.recipient,v.edition)=(current_offer.owner_subject,current_offer.item,current_offer.contract_key,current_offer.recipient,wanted) AND v.intent='decline')
    THEN RAISE EXCEPTION 'Decision is final for this edition' USING ERRCODE='WF409'; END IF;
    INSERT INTO webos_contracts.decision(owner_subject,item,contract_key,recipient,edition,party,intent)
        VALUES(current_offer.owner_subject,current_offer.item,current_offer.contract_key,current_offer.recipient,wanted,signer,choice);
END;
$$;
-- Companions can see precisely the addressed PDF and decisions, including superseded editions.
CREATE VIEW webos_contracts.review AS
SELECT a.id, o.edition, o.owner_subject, a.recipient, t.title, d.digest,
       o.item::text||'.'||o.ordinal::text AS accepted_file, o.issued_at,
       o.edition=(SELECT max(recent.edition) FROM webos_contracts.offer recent
           WHERE (recent.owner_subject,recent.item,recent.contract_key,recent.recipient)=(o.owner_subject,o.item,o.contract_key,o.recipient)) AS current,
       coalesce((SELECT jsonb_agg(jsonb_build_object('party',v.party,'actor',
           CASE WHEN v.party='landlord' THEN o.owner_subject ELSE a.recipient END,
           'intent',v.intent,'at',to_char(v.decided_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')) ORDER BY v.party)
         FROM webos_contracts.decision v WHERE (v.owner_subject,v.item,v.contract_key,v.recipient,v.edition)=(o.owner_subject,o.item,o.contract_key,o.recipient,o.edition)),'[]') AS decisions, o.contract_key
FROM webos_contracts.offer o JOIN webos_contracts.agreement a USING(owner_subject,item,contract_key,recipient)
JOIN webos_contracts.source_title t USING(owner_subject,item,contract_key,ordinal)
JOIN webos_contracts.source_document d USING(owner_subject,item,contract_key,ordinal,document_key);

CREATE FUNCTION webos_contracts.list_reviews(after_id uuid, after_edition integer)
RETURNS SETOF webos_contracts.review LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_contracts.actor();
BEGIN
    RETURN QUERY SELECT r.* FROM webos_contracts.review r WHERE actor IN (r.owner_subject,r.recipient)
        AND (after_id IS NULL OR (r.id,r.edition)>(after_id,after_edition))
        ORDER BY r.id,r.edition LIMIT 50;
END;
$$;

CREATE FUNCTION webos_contracts.review_pdf(thread_id uuid, wanted integer, expected_sha text)
RETURNS bytea LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE actor text := webos_contracts.actor(); payload bytea;
BEGIN
    SELECT c.bytes INTO payload FROM webos_contracts.review r JOIN webos_files.content c ON c.digest=r.digest
        WHERE (r.id,r.edition,r.digest)=(thread_id,wanted,expected_sha) AND actor IN (r.owner_subject,r.recipient);
    IF NOT FOUND THEN RAISE EXCEPTION 'Review unavailable' USING ERRCODE='42501'; END IF;
    RETURN payload;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_contracts FROM PUBLIC;
COMMIT;
