BEGIN;

-- App preview and Contracts book access are separate while Contracts is in preview.
CREATE FUNCTION webos_contracts.require_retirable_team_book() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    PERFORM FROM webos_teams.project p
    WHERE (p.business,p.project,p.kind)=(NEW.business,NEW.project,'contracts')
      AND NOT webos_contracts.book_available_to(p.owner_subject);
    IF FOUND THEN RETURN NULL; END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION webos_contracts.require_retirable_team_book() FROM PUBLIC;
CREATE TRIGGER require_retirable_contract_book
BEFORE INSERT ON webos_teams.retired_project
FOR EACH ROW EXECUTE FUNCTION webos_contracts.require_retirable_team_book();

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
LEFT JOIN webos_files.command_only_account limited ON limited.subject=p.owner_subject
LEFT JOIN webos_teams.enrolled en ON en.subject=p.owner_subject
LEFT JOIN webos_teams.registered_access registry ON registry.enabled
JOIN webos_teams.member m ON (m.business,m.subject,m.role)=(p.business,p.owner_subject,'manager')
JOIN webos_files.home h ON h.subject=p.owner_subject AND h.enabled AND h.state='ready'
JOIN webos_files.home_permission hp ON hp.subject=h.subject AND hp.operation='read' AND hp.allowed
WHERE ((published.app IS NOT NULL AND limited.subject IS NULL) OR (access.subject IS NOT NULL AND preview.subject IS NOT NULL))
  AND (registry.enabled IS TRUE OR en.subject IS NOT NULL)
  AND NOT EXISTS(SELECT FROM webos_teams.retired_project r WHERE (r.business,r.project)=(s.business,s.project))
UNION ALL
SELECT s.business,s.project,r.subject,r.id,r.name,r.ordinal,r.digest,r.size,b.book,b.project_id,r.catalog
FROM webos_contracts.shared_book s JOIN webos_teams.retired_project_entry r USING(business,project)
JOIN webos_contracts.book b ON (b.owner_subject,b.item,b.ordinal,b.project_id)=(r.subject,r.id,r.ordinal,s.project_id)
WHERE r.kind='contracts';

CREATE OR REPLACE FUNCTION webos_contracts.team_book_sources()
RETURNS TABLE(business uuid,project uuid,book_name text,permission text,catalog boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_contracts.team_actor('read');
BEGIN
    RETURN QUERY SELECT s.business,s.project,s.name,
        CASE WHEN archived.project IS NULL AND EXISTS(SELECT FROM webos_teams.project_grant e
            WHERE (e.business,e.project,e.subject,e.command)=(s.business,s.project,who,'contracts.edit-book'))
             THEN 'edit' ELSE 'read' END,s.catalog
    FROM webos_contracts.current_shared s JOIN webos_teams.project_grant g USING(business,project)
    LEFT JOIN webos_teams.retired_project archived USING(business,project)
    WHERE g.subject=who AND g.command='contracts.read-book' ORDER BY s.name,s.project;
END;
$$;

CREATE OR REPLACE FUNCTION webos_contracts.assigned_book(team uuid,target uuid,op text) RETURNS webos_contracts.current_shared
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE p webos_teams.project; f webos_contracts.current_shared; archived webos_files.current_entry;
BEGIN
    PERFORM webos_contracts.team_actor(op);
    IF op='read' THEN
        archived:=webos_teams.archived_project_read(team,target,'contracts','contracts.read-book');
    END IF;
    IF archived.id IS NULL THEN
        p:=webos_teams.assigned_project(team,target,'contracts','contracts.read-book','read');
        IF op='replace' THEN PERFORM webos_teams.assigned_project(team,target,'contracts','contracts.edit-book','replace'); END IF;
        IF NOT webos_files.app_available_to('contracts',p.owner_subject) OR NOT webos_contracts.book_available_to(p.owner_subject) THEN
            RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501';
        END IF;
    END IF;
    SELECT * INTO f FROM webos_contracts.current_shared s WHERE (s.business,s.project)=(team,target)
        AND (op='read' OR NOT EXISTS(SELECT FROM webos_teams.retired_project a WHERE (a.business,a.project)=(team,target)));
    IF NOT FOUND THEN RAISE EXCEPTION 'Shared book unavailable' USING ERRCODE='42501'; END IF;
    RETURN f;
END;
$$;

COMMIT;
