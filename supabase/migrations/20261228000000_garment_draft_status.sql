-- Roadmap lot 1 (SM-036) : nouveau statut « brouillon » pour les fiches
-- incomplètes, invisibles des clients.
--
-- Ajouté seul dans sa migration : une nouvelle valeur d'énumération ne peut
-- pas être utilisée dans la transaction qui la crée. Les migrations suivantes
-- comparent d'ailleurs `status::text` pour ne pas en dépendre.
alter type garment_status add value if not exists 'draft';
