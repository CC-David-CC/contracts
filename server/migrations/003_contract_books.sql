BEGIN;
CREATE DOMAIN webos_contracts.local_id AS text CHECK (VALUE ~ '^[A-Za-z0-9_-]{1,64}$');
CREATE DOMAIN webos_contracts.currency_code AS text CHECK (VALUE ~ '^[A-Z]{3}$');
CREATE DOMAIN webos_contracts.day_text AS text CHECK (VALUE='' OR
    (VALUE ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND to_char(VALUE::date,'YYYY-MM-DD')=VALUE));

-- Each attrs value is the flat scalar part of one row. Null placeholders preserve
-- optional field presence on the wire, without storing a second copy of its value.
CREATE FUNCTION webos_contracts.scalar_fields(obj jsonb, separated text[]) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE result jsonb;
BEGIN
    IF jsonb_typeof(obj) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Expected an object in the Contracts book' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT FROM jsonb_each(obj - separated) e WHERE jsonb_typeof(e.value) IN ('array','object')) THEN
        RAISE EXCEPTION 'Unsupported nested Contracts field' USING ERRCODE='22023';
    END IF;
    SELECT coalesce(jsonb_object_agg(key,CASE WHEN key=ANY(separated) THEN 'null'::jsonb ELSE value END),'{}') INTO result FROM jsonb_each(obj);
    RETURN result;
END;
$$;
CREATE FUNCTION webos_contracts.with_fields(attrs jsonb, separated jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT attrs || coalesce((SELECT jsonb_object_agg(key,value) FROM jsonb_each(separated) WHERE attrs ? key),'{}');
$$;

CREATE TABLE webos_contracts.book_access (subject text PRIMARY KEY REFERENCES webos_identity.subject);
CREATE TABLE webos_contracts.book (
    book bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_subject text NOT NULL, item uuid NOT NULL, ordinal bigint NOT NULL,
    project_id text NOT NULL CHECK(length(project_id)>0), header jsonb NOT NULL, backup jsonb NOT NULL, settings jsonb NOT NULL,
    default_currency webos_contracts.currency_code, reporting_currency webos_contracts.currency_code,
    UNIQUE(owner_subject,item,ordinal), FOREIGN KEY(owner_subject,item,ordinal) REFERENCES webos_files.revision
);
CREATE TABLE webos_contracts.contact (
    book bigint REFERENCES webos_contracts.book, id webos_contracts.local_id, pos integer NOT NULL CHECK(pos>0),
    name text, company text, role_label text, email text, phone text, attrs jsonb NOT NULL,
    PRIMARY KEY(book,id), UNIQUE(book,pos)
);
CREATE TABLE webos_contracts.location (
    book bigint REFERENCES webos_contracts.book, id webos_contracts.local_id, pos integer NOT NULL CHECK(pos>0),
    name text NOT NULL CHECK(name=btrim(name) AND length(name) BETWEEN 1 AND 80), zone text NOT NULL, attrs jsonb NOT NULL,
    PRIMARY KEY(book,id), UNIQUE(book,pos)
);
CREATE UNIQUE INDEX contract_location_name ON webos_contracts.location(book,lower(name));
CREATE TABLE webos_contracts.exchange_rate (
    book bigint REFERENCES webos_contracts.book, currency webos_contracts.currency_code, rate numeric NOT NULL CHECK(rate>0),
    quoted_on webos_contracts.day_text, attrs jsonb NOT NULL, PRIMARY KEY(book,currency)
);
CREATE TABLE webos_contracts.contract (
    book bigint REFERENCES webos_contracts.book, id webos_contracts.local_id, pos integer NOT NULL CHECK(pos>0),
    title text NOT NULL CHECK(btrim(title)<>''), contact webos_contracts.local_id, location webos_contracts.local_id,
    amount numeric, currency webos_contracts.currency_code, starts webos_contracts.day_text, ends webos_contracts.day_text,
    kind text CHECK(kind IN ('service','vendor','nda','employment','lease','license','other')),
    status text CHECK(status IN ('active','draft','terminated')), billing text CHECK(billing IN ('one-time','monthly','quarterly','annual')), attrs jsonb NOT NULL,
    PRIMARY KEY(book,id), UNIQUE(book,pos), FOREIGN KEY(book,contact) REFERENCES webos_contracts.contact,
    FOREIGN KEY(book,location) REFERENCES webos_contracts.location,
    CHECK(nullif(ends,'') IS NULL OR nullif(starts,'') IS NULL OR starts<=ends)
);
CREATE TABLE webos_contracts.tag (
    book bigint, contract webos_contracts.local_id, pos integer CHECK(pos>0), label text NOT NULL,
    PRIMARY KEY(book,contract,pos), FOREIGN KEY(book,contract) REFERENCES webos_contracts.contract
);
CREATE TABLE webos_contracts.renewal (
    book bigint, contract webos_contracts.local_id, kind text NOT NULL CHECK(kind IN ('notice-given','renewing','not-renewing','snoozed')),
    decided webos_contracts.day_text NOT NULL CHECK(decided<>''), term_end webos_contracts.day_text, until_day webos_contracts.day_text,
    attrs jsonb NOT NULL, PRIMARY KEY(book,contract), FOREIGN KEY(book,contract) REFERENCES webos_contracts.contract,
    CHECK(kind<>'snoozed' OR (until_day IS NOT NULL AND until_day>decided))
);
CREATE TABLE webos_contracts.term (
    book bigint, contract webos_contracts.local_id, ends webos_contracts.day_text CHECK(ends<>''), starts webos_contracts.day_text,
    ending text NOT NULL CHECK(ending IN ('renewed','notice-given','expired','terminated')),
    amount numeric, currency webos_contracts.currency_code, attrs jsonb NOT NULL,
    PRIMARY KEY(book,contract,ends), FOREIGN KEY(book,contract) REFERENCES webos_contracts.contract, CHECK(starts<=ends)
);
CREATE TABLE webos_contracts.obligation (
    book bigint, contract webos_contracts.local_id, id webos_contracts.local_id, pos integer NOT NULL CHECK(pos>0),
    due webos_contracts.day_text, duty text, responsible text CHECK(responsible IN ('us','them','mutual')), done boolean,
    attrs jsonb NOT NULL, PRIMARY KEY(book,contract,id), UNIQUE(book,contract,pos),
    FOREIGN KEY(book,contract) REFERENCES webos_contracts.contract
);
CREATE TABLE webos_contracts.recurrence (
    book bigint, contract webos_contracts.local_id, obligation webos_contracts.local_id,
    cadence text NOT NULL CHECK(cadence IN ('monthly','quarterly','annually')), anchor webos_contracts.day_text NOT NULL CHECK(anchor<>''),
    until_day webos_contracts.day_text, occurrences integer CHECK(occurrences BETWEEN 1 AND 240), contract_end boolean,
    attrs jsonb NOT NULL, PRIMARY KEY(book,contract,obligation), FOREIGN KEY(book,contract,obligation) REFERENCES webos_contracts.obligation,
    CHECK(nullif(until_day,'') IS NULL OR until_day>=anchor),
    CHECK(num_nonnulls(nullif(until_day,''),occurrences,nullif(contract_end,false))<=1)
);
CREATE TABLE webos_contracts.completion (
    book bigint, contract webos_contracts.local_id, obligation webos_contracts.local_id, pos integer CHECK(pos>0),
    due webos_contracts.day_text, done_at numeric NOT NULL, attrs jsonb NOT NULL, PRIMARY KEY(book,contract,obligation,pos),
    FOREIGN KEY(book,contract,obligation) REFERENCES webos_contracts.obligation
);
CREATE TABLE webos_contracts.attachment (
    book bigint, contract webos_contracts.local_id, id webos_contracts.local_id, pos integer NOT NULL CHECK(pos>0),
    path text NOT NULL, digest text NOT NULL REFERENCES webos_files.content, attrs jsonb NOT NULL,
    PRIMARY KEY(book,contract,id), UNIQUE(book,path), UNIQUE(book,contract,pos), FOREIGN KEY(book,contract) REFERENCES webos_contracts.contract,
    CHECK(split_part(path,'/',1)='contract-manager' AND split_part(path,'/',2)='docs'
       AND split_part(path,'/',3)=contract AND cardinality(string_to_array(path,'/'))=4
       AND split_part(path,'/',4) NOT IN ('','.','..') AND strpos(path,chr(92))=0)
);

-- Reconstruct independent collections separately. Joining tags, attachments
-- and obligations before aggregating would multiply their values.
CREATE VIEW webos_contracts.obligation_document AS
SELECT o.book,o.contract,o.pos,webos_contracts.with_fields(o.attrs,jsonb_build_object('id',o.id,'due',o.due,'text',o.duty,'owner',o.responsible,'done',o.done,
    'repeat',(SELECT webos_contracts.with_fields(r.attrs,jsonb_build_object('every',r.cadence,'anchor',r.anchor,'count',r.occurrences,
        'until',r.until_day,'contractEnd',r.contract_end)) FROM webos_contracts.recurrence r
        WHERE (r.book,r.contract,r.obligation)=(o.book,o.contract,o.id)),
    'history',coalesce((SELECT jsonb_agg(webos_contracts.with_fields(h.attrs,jsonb_build_object('due',h.due,'doneAt',h.done_at)) ORDER BY h.pos)
        FROM webos_contracts.completion h WHERE (h.book,h.contract,h.obligation)=(o.book,o.contract,o.id)),'[]'))) AS doc
FROM webos_contracts.obligation o;

CREATE VIEW webos_contracts.contract_document AS
SELECT c.book,c.pos,webos_contracts.with_fields(c.attrs,jsonb_build_object('id',c.id,'title',c.title,'contactId',c.contact,'locationId',c.location,
    'timeZone',l.zone,'type',c.kind,'status',c.status,'billing',c.billing,'value',c.amount,'currency',c.currency,'startDate',c.starts,'endDate',c.ends,
    'tags',coalesce((SELECT jsonb_agg(t.label ORDER BY t.pos) FROM webos_contracts.tag t WHERE (t.book,t.contract)=(c.book,c.id)),'[]'),
    'obligations',coalesce((SELECT jsonb_agg(o.doc ORDER BY o.pos) FROM webos_contracts.obligation_document o WHERE (o.book,o.contract)=(c.book,c.id)),'[]'),
    'documents',coalesce((SELECT jsonb_agg(webos_contracts.with_fields(a.attrs,jsonb_build_object('id',a.id,'path',a.path,'size',octet_length(f.bytes))) ORDER BY a.pos)
        FROM webos_contracts.attachment a JOIN webos_files.content f USING(digest) WHERE (a.book,a.contract)=(c.book,c.id)),'[]'),
    'decision',(SELECT webos_contracts.with_fields(r.attrs,jsonb_build_object('kind',r.kind,'date',r.decided,'forTermEnd',r.term_end,'until',r.until_day))
        FROM webos_contracts.renewal r WHERE (r.book,r.contract)=(c.book,c.id)),
    'termHistory',coalesce((SELECT jsonb_agg(webos_contracts.with_fields(t.attrs,jsonb_build_object('start',t.starts,'end',t.ends,'ended',t.ending,'value',t.amount,'currency',t.currency)) ORDER BY t.ends)
        FROM webos_contracts.term t WHERE (t.book,t.contract)=(c.book,c.id)),'[]'))) AS doc
FROM webos_contracts.contract c LEFT JOIN webos_contracts.location l ON (l.book,l.id)=(c.book,c.location);

CREATE FUNCTION webos_contracts.export_book(snap bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
SELECT webos_contracts.with_fields(b.header,jsonb_build_object('projectId',b.project_id,
    'files',coalesce((SELECT jsonb_object_agg(a.path,replace(encode(f.bytes,'base64'),chr(10),'')) FROM webos_contracts.attachment a
        JOIN webos_files.content f USING(digest) WHERE a.book=b.book),'{}'),
    'backup',webos_contracts.with_fields(b.backup,jsonb_build_object(
        'settings',webos_contracts.with_fields(b.settings,jsonb_build_object('currency',b.default_currency,'reportingCurrency',b.reporting_currency,
            'locations',coalesce((SELECT jsonb_agg(webos_contracts.with_fields(l.attrs,jsonb_build_object('id',l.id,'name',l.name,'timeZone',l.zone)) ORDER BY l.pos) FROM webos_contracts.location l WHERE l.book=b.book),'[]'),
            'rates',coalesce((SELECT jsonb_object_agg(r.currency,webos_contracts.with_fields(r.attrs,jsonb_build_object('rate',r.rate,'at',r.quoted_on))) FROM webos_contracts.exchange_rate r WHERE r.book=b.book),'{}'))),
        'contacts',coalesce((SELECT jsonb_agg(webos_contracts.with_fields(c.attrs,jsonb_build_object('id',c.id,'name',c.name,'company',c.company,'role',c.role_label,'email',c.email,'phone',c.phone)) ORDER BY c.pos) FROM webos_contracts.contact c WHERE c.book=b.book),'[]'),
        'contracts',coalesce((SELECT jsonb_agg(c.doc ORDER BY c.pos) FROM webos_contracts.contract_document c WHERE c.book=b.book),'[]')))))
FROM webos_contracts.book b WHERE b.book=snap;
$$;

CREATE FUNCTION webos_contracts.import_book(owner_id text,file_id uuid,version_number bigint) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE raw text; doc jsonb; backup jsonb; settings jsonb; snap bigint; c record; o record; d record;
    r jsonb; payload bytea; file_digest text; local_key text; ob_key text; term_months numeric; steps integer;
BEGIN
    SELECT convert_from(f.bytes,'UTF8') INTO STRICT raw FROM webos_files.revision v JOIN webos_files.content f USING(digest)
    WHERE (v.subject,v.id,v.ordinal)=(owner_id,file_id,version_number);
    IF NOT (raw IS JSON OBJECT WITH UNIQUE KEYS) THEN RAISE EXCEPTION 'Expected unique JSON object keys' USING ERRCODE='22023'; END IF;
    doc:=raw::jsonb; backup:=doc->'backup'; settings:=backup->'settings';
    IF (doc->'app',doc->'version',jsonb_typeof(doc->'projectId'),backup->'app',backup->'version',
        jsonb_typeof(backup->'contacts'),jsonb_typeof(backup->'contracts')) IS DISTINCT FROM
        ('"contracts"'::jsonb,'1'::jsonb,'string'::text,'"contract-manager"'::jsonb,'1'::jsonb,'array'::text,'array'::text) THEN
        RAISE EXCEPTION 'Expected a Contracts project and supported backup schema' USING ERRCODE='22023';
    END IF;
    INSERT INTO webos_files.versioned_item VALUES(owner_id,file_id) ON CONFLICT DO NOTHING;
    INSERT INTO webos_contracts.book(owner_subject,item,ordinal,project_id,header,backup,settings,default_currency,reporting_currency)
    VALUES(owner_id,file_id,version_number,doc->>'projectId',webos_contracts.scalar_fields(doc,ARRAY['projectId','backup','files']),
        webos_contracts.scalar_fields(backup,ARRAY['contacts','contracts','settings']),webos_contracts.scalar_fields(settings,ARRAY['locations','rates','currency','reportingCurrency']),settings->>'currency',settings->>'reportingCurrency')
    RETURNING book INTO snap;
    INSERT INTO webos_contracts.contact
        SELECT snap,v->>'id',n,v->>'name',v->>'company',v->>'role',v->>'email',v->>'phone',
            webos_contracts.scalar_fields(v,ARRAY['id','name','company','role','email','phone']) FROM jsonb_array_elements(backup->'contacts') WITH ORDINALITY t(v,n);
    INSERT INTO webos_contracts.location
        SELECT snap,v->>'id',n,v->>'name',v->>'timeZone',webos_contracts.scalar_fields(v,ARRAY['id','name','timeZone'])
        FROM jsonb_array_elements(settings->'locations') WITH ORDINALITY t(v,n);
    IF EXISTS(SELECT FROM webos_contracts.location l WHERE l.book=snap AND NOT EXISTS(SELECT FROM pg_timezone_names z WHERE z.name=l.zone)) THEN
        RAISE EXCEPTION 'Unknown location time zone' USING ERRCODE='22023';
    END IF;
    INSERT INTO webos_contracts.exchange_rate
        SELECT snap,key,(value->>'rate')::numeric,value->>'at',webos_contracts.scalar_fields(value,ARRAY['rate','at']) FROM jsonb_each(settings->'rates');

    FOR c IN SELECT v,n FROM jsonb_array_elements(backup->'contracts') WITH ORDINALITY t(v,n) LOOP
        local_key:=c.v->>'id';
        IF jsonb_typeof(c.v->'documents') IS DISTINCT FROM 'array' OR jsonb_typeof(c.v->'obligations') IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Expected contract attachments and obligations' USING ERRCODE='22023';
        END IF;
        INSERT INTO webos_contracts.contract VALUES(snap,local_key,c.n,c.v->>'title',c.v->>'contactId',c.v->>'locationId',
            (c.v->>'value')::numeric,c.v->>'currency',c.v->>'startDate',c.v->>'endDate',c.v->>'type',c.v->>'status',c.v->>'billing',
            webos_contracts.scalar_fields(c.v,ARRAY['id','title','contactId','locationId','timeZone','value','currency','startDate','endDate',
                'tags','decision','termHistory','documents','obligations','type','status','billing']));
        -- The input timezone must match the location even if the key is missing.
        IF c.v->>'locationId' IS NOT NULL AND (c.v->>'timeZone') IS DISTINCT FROM
            (SELECT zone FROM webos_contracts.location WHERE book=snap AND id=c.v->>'locationId') THEN
            RAISE EXCEPTION 'Agreement location and timezone disagree' USING ERRCODE='22023';
        END IF;
        INSERT INTO webos_contracts.tag SELECT snap,local_key,n,v FROM jsonb_array_elements_text(c.v->'tags') WITH ORDINALITY t(v,n);
        r:=c.v->'decision';
        IF r IS NOT NULL AND r<>'null' THEN
            INSERT INTO webos_contracts.renewal VALUES(snap,local_key,r->>'kind',r->>'date',r->>'forTermEnd',r->>'until',
                webos_contracts.scalar_fields(r,ARRAY['kind','date','forTermEnd','until']));
            IF nullif(r->>'forTermEnd','') IS NULL AND nullif(c.v->>'endDate','') IS NOT NULL THEN
                RAISE EXCEPTION 'Decision must identify its contract term' USING ERRCODE='22023';
            ELSIF nullif(r->>'forTermEnd','') IS NOT NULL AND (r->>'forTermEnd') IS DISTINCT FROM (c.v->>'endDate') THEN
                term_months:=greatest(1,coalesce(nullif((c.v->>'termMonths')::numeric,0),12));
                steps:=((substring(r->>'forTermEnd',1,4)::int-substring(c.v->>'endDate',1,4)::int)*12+
                    substring(r->>'forTermEnd',6,2)::int-substring(c.v->>'endDate',6,2)::int);
                IF c.v->'autoRenew' IS DISTINCT FROM 'true'::jsonb OR steps IS NULL OR steps<=0 OR steps>term_months*1200
                    OR mod(steps,term_months)<>0 OR ((c.v->>'endDate')::date+make_interval(months=>steps))::date<>(r->>'forTermEnd')::date THEN
                    RAISE EXCEPTION 'Decision is outside its contract renewal schedule' USING ERRCODE='22023';
                END IF;
            END IF;
        END IF;
        INSERT INTO webos_contracts.term
            SELECT snap,local_key,v->>'end',v->>'start',v->>'ended',(v->>'value')::numeric,v->>'currency',
                webos_contracts.scalar_fields(v,ARRAY['end','start','ended','value','currency']) FROM jsonb_array_elements(c.v->'termHistory') t(v);
        FOR o IN SELECT v,n FROM jsonb_array_elements(c.v->'obligations') WITH ORDINALITY t(v,n) LOOP
            ob_key:=o.v->>'id';
            INSERT INTO webos_contracts.obligation VALUES(snap,local_key,ob_key,o.n,o.v->>'due',o.v->>'text',o.v->>'owner',(o.v->>'done')::boolean,
                webos_contracts.scalar_fields(o.v,ARRAY['id','due','repeat','history','text','owner','done']));
            r:=o.v->'repeat';
            IF r IS NOT NULL AND r<>'null' THEN
                INSERT INTO webos_contracts.recurrence VALUES(snap,local_key,ob_key,r->>'every',r->>'anchor',r->>'until',
                    (r->>'count')::integer,(r->>'contractEnd')::boolean,webos_contracts.scalar_fields(r,ARRAY['every','anchor','until','count','contractEnd']));
            END IF;
            INSERT INTO webos_contracts.completion
                SELECT snap,local_key,ob_key,n,v->>'due',(v->>'doneAt')::numeric,webos_contracts.scalar_fields(v,ARRAY['due','doneAt'])
                FROM jsonb_array_elements(o.v->'history') WITH ORDINALITY t(v,n);
        END LOOP;
        FOR d IN SELECT v,n FROM jsonb_array_elements(c.v->'documents') WITH ORDINALITY t(v,n) LOOP
            IF jsonb_typeof(doc->'files'->(d.v->>'path')) IS DISTINCT FROM 'string' THEN
                RAISE EXCEPTION 'Expected the attachment bytes for the referenced path' USING ERRCODE='22023';
            END IF;
            payload:=decode(doc->'files'->>(d.v->>'path'),'base64'); file_digest:=encode(sha256(payload),'hex');
            IF d.v->'size' IS DISTINCT FROM to_jsonb(octet_length(payload)) THEN
                RAISE EXCEPTION 'Attachment size differs from book' USING ERRCODE='22023';
            END IF;
            INSERT INTO webos_files.content(bytes) VALUES(payload) ON CONFLICT DO NOTHING;
            INSERT INTO webos_contracts.attachment VALUES(snap,local_key,d.v->>'id',d.n,d.v->>'path',file_digest,
                webos_contracts.scalar_fields(d.v,ARRAY['id','path','size']));
        END LOOP;
    END LOOP;
    IF webos_contracts.export_book(snap) IS DISTINCT FROM doc THEN
        RAISE EXCEPTION 'Contract facts differ from submitted project' USING ERRCODE='22023';
    END IF;
EXCEPTION WHEN data_exception OR integrity_constraint_violation THEN
    RAISE EXCEPTION 'Invalid Contracts book' USING ERRCODE='22023';
END;
$$;

-- Follow stable Files IDs across renames. Enrolling an existing owner and writes
-- use the same Files lock, so a revision cannot escape the transition.
CREATE FUNCTION webos_contracts.capture_book() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE tracked boolean;
BEGIN
    SELECT EXISTS(SELECT FROM webos_contracts.book WHERE owner_subject=NEW.subject AND item=NEW.id) INTO tracked;
    IF NOT tracked AND NOT EXISTS(SELECT FROM webos_files.location WHERE subject=NEW.subject AND id=NEW.id AND lower(name) LIKE '%.contractbook') THEN
        RETURN NEW;
    END IF;
    PERFORM FROM webos_contracts.book_access WHERE subject=NEW.subject FOR SHARE;
    IF FOUND THEN PERFORM webos_contracts.import_book(NEW.subject,NEW.id,NEW.ordinal);
    ELSIF tracked THEN RAISE EXCEPTION 'Contracts project unavailable' USING ERRCODE='42501'; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER contracts_capture_book AFTER INSERT ON webos_files.revision FOR EACH ROW EXECUTE FUNCTION webos_contracts.capture_book();

CREATE FUNCTION webos_contracts.adopt_book_name() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE version_number bigint;
BEGIN
    IF lower(NEW.name) NOT LIKE '%.contractbook' THEN RETURN NEW; END IF;
    PERFORM FROM webos_contracts.book_access WHERE subject=NEW.subject FOR SHARE;
    IF NOT FOUND THEN RETURN NEW; END IF;
    SELECT max(ordinal) INTO version_number FROM webos_files.revision WHERE subject=NEW.subject AND id=NEW.id;
    IF version_number IS NOT NULL AND NOT EXISTS(SELECT FROM webos_contracts.book WHERE (owner_subject,item,ordinal)=(NEW.subject,NEW.id,version_number)) THEN
        PERFORM webos_contracts.import_book(NEW.subject,NEW.id,version_number);
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER contracts_adopt_name AFTER UPDATE OF name ON webos_files.location FOR EACH ROW EXECUTE FUNCTION webos_contracts.adopt_book_name();

CREATE FUNCTION webos_contracts.enable_books(owner_id text) RETURNS integer
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE e record; loaded integer:=0;
BEGIN
    PERFORM pg_advisory_xact_lock(4831,0);
    INSERT INTO webos_contracts.book_access VALUES(owner_id) ON CONFLICT DO NOTHING;
    FOR e IN SELECT id,ordinal FROM webos_files.current_entry f WHERE subject=owner_id AND NOT directory
        AND lower(name) LIKE '%.contractbook' AND NOT EXISTS(SELECT FROM webos_contracts.book b WHERE
        (b.owner_subject,b.item,b.ordinal)=(f.subject,f.id,f.ordinal)) LOOP
        PERFORM webos_contracts.import_book(owner_id,e.id,e.ordinal); loaded:=loaded+1;
    END LOOP;
    RETURN loaded;
END;
$$;
CREATE FUNCTION webos_contracts.open_book(names text[],file_id uuid,wanted bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_files.actor_for('read'); snap bigint; e record;
BEGIN
    SELECT book INTO snap FROM webos_contracts.book WHERE (owner_subject,item,ordinal)=(who,file_id,wanted);
    IF NOT FOUND THEN RETURN NULL; END IF;
    PERFORM FROM webos_contracts.book_access WHERE subject=who FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Contracts project unavailable' USING ERRCODE='42501'; END IF;
    SELECT * INTO STRICT e FROM webos_files.file_info(names);
    IF (e.id,e.ordinal) IS DISTINCT FROM (file_id,wanted) THEN RAISE EXCEPTION 'File revision changed' USING ERRCODE='WF409'; END IF;
    RETURN webos_contracts.export_book(snap)::text;
END;
$$;
DO $$
DECLARE tab text;
BEGIN
    FOREACH tab IN ARRAY ARRAY['book_access','book','contact','location','exchange_rate','contract','tag','renewal','term','obligation','recurrence','completion','attachment'] LOOP
        EXECUTE format('ALTER TABLE webos_contracts.%I ENABLE ROW LEVEL SECURITY',tab);
    END LOOP;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_contracts FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA webos_contracts FROM PUBLIC;
COMMIT;
