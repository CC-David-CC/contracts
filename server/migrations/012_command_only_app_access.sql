BEGIN;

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
  AND (registry.enabled IS TRUE OR en.subject IS NOT NULL);

COMMIT;
