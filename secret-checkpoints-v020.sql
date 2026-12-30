BEGIN;
CREATE TABLE IF NOT EXISTS ghost_private.secret_points (
 adventure_id bigint NOT NULL REFERENCES ghost_private.adventures(id) ON DELETE CASCADE,
 id uuid NOT NULL, lat double precision NOT NULL CHECK(lat BETWEEN -90 AND 90), lng double precision NOT NULL CHECK(lng BETWEEN -180 AND 180),
 radius integer NOT NULL CHECK(radius BETWEEN 10 AND 100), stage integer, payload jsonb NOT NULL, PRIMARY KEY(adventure_id,id));
CREATE TABLE IF NOT EXISTS ghost_private.secret_hits (
 token uuid NOT NULL REFERENCES ghost_private.sessions(token) ON DELETE CASCADE, id uuid NOT NULL, payload jsonb NOT NULL, hit_at timestamptz DEFAULT now(), PRIMARY KEY(token,id));
REVOKE ALL ON ghost_private.secret_points,ghost_private.secret_hits FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION ghost_private.sync_secret_points() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE doc jsonb; p jsonb; k text; u text;
BEGIN
 IF NEW.studio_draft_id IS NULL THEN RETURN NEW; END IF;
 SELECT document INTO doc FROM public.gm_studio_drafts WHERE id=NEW.studio_draft_id AND version=NEW.studio_version;
 IF NOT FOUND THEN RETURN NEW; END IF;
 DELETE FROM ghost_private.secret_points WHERE adventure_id=NEW.id;
 IF jsonb_array_length(coalesce(doc->'secretPoints','[]'::jsonb))>100 THEN RAISE EXCEPTION 'Maximum 100 secret points'; END IF;
 FOR p IN SELECT value FROM jsonb_array_elements(coalesce(doc->'secretPoints','[]'::jsonb)) LOOP
 k:=p->>'type'; u:=coalesce(p->>'url','');
 IF k IS NULL OR k NOT IN ('message','audio','video','image','simulated call','evidence unlocked') OR (u<>'' AND u !~ '^https://[^/@[:space:]]+([/?#]|$)') OR (k IN ('audio','video','image') AND u='') OR (u='' AND coalesce(p->>'body','')='') THEN RAISE EXCEPTION 'Invalid secret event'; END IF;
 INSERT INTO ghost_private.secret_points VALUES(NEW.id,(p->>'id')::uuid,(p->>'lat')::float8,(p->>'long')::float8,(p->>'radius')::integer,nullif(p->>'stage','')::integer,jsonb_build_object('id','secret:'||(p->>'id'),'type',k,'sender',left(coalesce(p->>'sender','Unknown sender'),120),'body',left(coalesce(p->>'body',''),10000),'url',u,'mediaKind',CASE WHEN k='simulated call' THEN 'audio' ELSE k END,'checkpoint','Secret encounter','trigger','arrival','collectMode','automatic'));
 END LOOP;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS cmh_secret_publish ON ghost_private.adventures;
CREATE TRIGGER cmh_secret_publish AFTER INSERT OR UPDATE OF studio_version ON ghost_private.adventures FOR EACH ROW EXECUTE FUNCTION ghost_private.sync_secret_points();
CREATE OR REPLACE FUNCTION public.gm_secret_scan(p_token uuid,p_lat double precision DEFAULT NULL,p_lng double precision DEFAULT NULL,p_accuracy double precision DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE aid bigint; st integer; finished boolean;
BEGIN
 SELECT c.adventure_id,s.step INTO aid,st FROM ghost_private.sessions s JOIN ghost_private.codes c ON c.code=s.code WHERE s.token=p_token AND c.enabled;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid session'; END IF;
 SELECT NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=st) INTO finished;
 IF NOT finished AND p_lat BETWEEN -90 AND 90 AND p_lng BETWEEN -180 AND 180 AND p_accuracy BETWEEN 0 AND 50 THEN
 INSERT INTO ghost_private.secret_hits(token,id,payload)
 SELECT p_token,p.id,p.payload||jsonb_build_object('step',st) FROM ghost_private.secret_points p WHERE p.adventure_id=aid AND (p.stage IS NULL OR p.stage=st)
 AND 12742000*asin(sqrt(least(1,greatest(0,power(sin(radians(p.lat-p_lat)/2),2)+cos(radians(p.lat))*cos(radians(p_lat))*power(sin(radians(p.lng-p_lng)/2),2)))))<=p.radius
 ON CONFLICT DO NOTHING;
 END IF;
 RETURN coalesce((SELECT jsonb_agg(payload ORDER BY hit_at,id) FROM ghost_private.secret_hits WHERE token=p_token),'[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.gm_secret_scan(uuid,double precision,double precision,double precision) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_secret_scan(uuid,double precision,double precision,double precision) TO anon,authenticated;
COMMIT;