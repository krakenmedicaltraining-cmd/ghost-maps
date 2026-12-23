-- City Mystery Hunt v0.17 | First run account-dashboard-v016.sql if not already installed.
-- Custom certificate designs publish with the existing Studio release; awards snapshot the design.
BEGIN;
ALTER TABLE ghost_private.adventures ADD COLUMN IF NOT EXISTS certificate_design jsonb NOT NULL DEFAULT '{"heading":"Certificate of completion","issuer":"CITY MYSTERY HUNT","presented":"Presented to","completion":"For successfully completing","footer":"Adventure achievement · not an accredited qualification","background":"#fffdf5","ink":"#24323a","accent":"#987136","font":"classic","border":"double","logo":"brand","logoUrl":"","showScore":true}'::jsonb;

CREATE OR REPLACE FUNCTION ghost_private.gm_certificate_design(p_design jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $$
DECLARE
 defaults jsonb:='{"heading":"Certificate of completion","issuer":"CITY MYSTERY HUNT","presented":"Presented to","completion":"For successfully completing","footer":"Adventure achievement · not an accredited qualification","background":"#fffdf5","ink":"#24323a","accent":"#987136","font":"classic","border":"double","logo":"brand","logoUrl":"","showScore":true}'::jsonb;
 item record; max_len integer; design jsonb;
BEGIN
 IF p_design IS NULL OR p_design='null'::jsonb THEN RETURN defaults; END IF;
 IF jsonb_typeof(p_design) IS DISTINCT FROM 'object' OR octet_length(p_design::text)>6000 THEN
   RAISE EXCEPTION 'Invalid certificate design';
 END IF;
 FOR item IN SELECT key,value FROM jsonb_each(p_design) LOOP
   IF NOT (defaults ? item.key) THEN RAISE EXCEPTION 'Unknown certificate setting: %',item.key; END IF;
   IF item.key='showScore' THEN
     IF jsonb_typeof(item.value) IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Invalid certificate score setting'; END IF;
   ELSE
     IF jsonb_typeof(item.value) IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid certificate setting: %',item.key; END IF;
     max_len:=CASE item.key WHEN 'heading' THEN 100 WHEN 'issuer' THEN 100 WHEN 'presented' THEN 80 WHEN 'completion' THEN 150 WHEN 'footer' THEN 180 WHEN 'logoUrl' THEN 1000 ELSE 30 END;
     IF char_length(item.value #>> '{}')>max_len THEN RAISE EXCEPTION 'Certificate setting too long: %',item.key; END IF;
   END IF;
 END LOOP;
 design:=defaults||p_design;
 IF (design->>'background') !~ '^#[0-9A-Fa-f]{6}$' OR (design->>'ink') !~ '^#[0-9A-Fa-f]{6}$' OR (design->>'accent') !~ '^#[0-9A-Fa-f]{6}$' THEN RAISE EXCEPTION 'Invalid certificate colour'; END IF;
 IF design->>'font' NOT IN ('classic','modern') OR design->>'border' NOT IN ('double','solid','minimal') OR design->>'logo' NOT IN ('brand','none','custom') THEN RAISE EXCEPTION 'Invalid certificate appearance'; END IF;
 IF coalesce(design->>'logoUrl','')<>'' AND (design->>'logoUrl') !~ '^https://[^[:space:]/@]+(/|$|[?#])' THEN RAISE EXCEPTION 'Certificate logo must use a direct HTTPS image URL'; END IF;
 RETURN design;
END $$;
REVOKE ALL ON FUNCTION ghost_private.gm_certificate_design(jsonb) FROM PUBLIC,anon,authenticated;

-- Studio already locks its saved draft and stamps studio_version when publishing/updating.
-- Copy that exact saved version only. Merely saving a draft never changes a live release.
CREATE OR REPLACE FUNCTION ghost_private.gm_publish_certificate_design()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE doc jsonb;
BEGIN
 IF NEW.studio_draft_id IS NULL OR NOT NEW.published THEN RETURN NEW; END IF;
 SELECT d.document INTO doc FROM public.gm_studio_drafts d WHERE d.id=NEW.studio_draft_id AND d.version=NEW.studio_version;
 IF FOUND THEN NEW.certificate_design:=ghost_private.gm_certificate_design(doc#>'{identity,certificateDesign}'); END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ghost_private.gm_publish_certificate_design() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS gm_publish_certificate_design ON ghost_private.adventures;
CREATE TRIGGER gm_publish_certificate_design BEFORE INSERT OR UPDATE OF studio_version ON ghost_private.adventures
FOR EACH ROW EXECUTE FUNCTION ghost_private.gm_publish_certificate_design();

-- Existing game engine issues one certificate per completed session via UPDATE ... RETURNING.
-- Attach the release's appearance at issuance, without changing any previous awards.
CREATE OR REPLACE FUNCTION ghost_private.gm_snapshot_certificate_design()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE design jsonb;
BEGIN
 IF OLD.certificate_snapshot IS NULL AND NEW.certificate_snapshot IS NOT NULL THEN
  SELECT a.certificate_design INTO design FROM ghost_private.codes c JOIN ghost_private.adventures a ON a.id=c.adventure_id WHERE c.code=NEW.code;
  NEW.certificate_snapshot:=NEW.certificate_snapshot||jsonb_build_object('design',ghost_private.gm_certificate_design(design));
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ghost_private.gm_snapshot_certificate_design() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS gm_snapshot_certificate_design ON ghost_private.sessions;
CREATE TRIGGER gm_snapshot_certificate_design BEFORE UPDATE OF certificate_snapshot ON ghost_private.sessions
FOR EACH ROW EXECUTE FUNCTION ghost_private.gm_snapshot_certificate_design();
COMMIT;
