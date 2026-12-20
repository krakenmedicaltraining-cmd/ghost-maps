BEGIN;
ALTER TABLE ghost_private.adventures ADD COLUMN IF NOT EXISTS studio_draft_id uuid, ADD COLUMN IF NOT EXISTS studio_version integer;
CREATE UNIQUE INDEX IF NOT EXISTS gm_studio_release_version ON ghost_private.adventures(studio_draft_id,studio_version);
CREATE OR REPLACE FUNCTION public.gm_studio_publish(p_draft_id uuid,p_version integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype; doc jsonb; p jsonb; aid bigint; i integer:=0; lat double precision; lng double precision; rad integer; mode text; media text; url text;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
SELECT * INTO d FROM public.gm_studio_drafts WHERE id=p_draft_id AND owner_id=auth.uid() FOR UPDATE;
IF NOT FOUND OR d.version IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'Save and reopen the latest draft first'; END IF;
SELECT id INTO aid FROM ghost_private.adventures WHERE studio_draft_id=d.id AND studio_version=d.version;
IF FOUND THEN RETURN jsonb_build_object('id',aid,'existing',true); END IF;
doc:=d.document;
IF coalesce(trim(doc->>'title'),'')='' OR coalesce(trim(doc->>'town'),'')='' THEN RAISE EXCEPTION 'Title and town required'; END IF;
IF coalesce(jsonb_typeof(doc->'locations'),'')<>'array' OR jsonb_array_length(doc->'locations')=0 THEN RAISE EXCEPTION 'Add checkpoints first'; END IF;
IF coalesce((doc#>>'{timeline,enabled}')::boolean,false) THEN RAISE EXCEPTION 'Branching gameplay is not supported yet'; END IF;
media:=coalesce(doc#>>'{timeline,introMediaType}','none'); url:=coalesce(doc#>>'{timeline,introMediaUrl}','');
IF media NOT IN ('none','audio','video') OR (media<>'none' AND url NOT LIKE 'https://%') THEN RAISE EXCEPTION 'Invalid introduction media'; END IF;
INSERT INTO ghost_private.adventures(title,town,description,organisation,briefing,intro_media_type,intro_media_url,published,studio_draft_id,studio_version)
VALUES(doc->>'title',doc->>'town',coalesce(doc->>'description',''),coalesce(doc#>>'{identity,organisation}',''),coalesce(doc#>>'{identity,briefing}',''),media,url,true,d.id,d.version) RETURNING id INTO aid;
FOR p IN SELECT value FROM jsonb_array_elements(doc->'locations') LOOP
IF coalesce(trim(p->>'name'),'')='' OR coalesce(trim(p#>>'{puzzle,question}'),'')='' OR coalesce(trim(p#>>'{puzzle,answer}'),'')='' THEN RAISE EXCEPTION 'Checkpoint % needs name, question and answer',i+1; END IF;
IF coalesce(jsonb_array_length(coalesce(p->'events','[]'::jsonb)),0)>0 OR coalesce(p#>>'{puzzle,assetId}','')<>'' THEN RAISE EXCEPTION 'Checkpoint % uses unsupported events or private assets',i+1; END IF;
IF coalesce(p#>>'{puzzle,type}','text') NOT IN ('text','numeric lock','cipher','observation') THEN RAISE EXCEPTION 'Unsupported puzzle type'; END IF;
IF coalesce(doc->'maps'->((p->>'floor')::integer)->>'mode','')<>'gps' THEN RAISE EXCEPTION 'Only outdoor maps are supported in this release'; END IF;
mode:=coalesce(p->>'activation','manual'); IF mode NOT IN ('manual','gps') OR coalesce(p->>'visibility','visible')<>'visible' THEN RAISE EXCEPTION 'Unsupported activation or hidden checkpoint'; END IF;
lat:=(p->>'lat')::double precision; lng:=(p->>'long')::double precision; rad:=coalesce((p->>'radius')::integer,30);
IF lat IS NULL OR lng IS NULL OR NOT(lat BETWEEN -90 AND 90 AND lng BETWEEN -180 AND 180 AND rad BETWEEN 5 AND 1000) THEN RAISE EXCEPTION 'Invalid coordinates or radius at checkpoint %',i+1; END IF;
INSERT INTO ghost_private.puzzles(adventure_id,step,title,location,story,question,answers,hint,evidence,latitude,longitude,radius,activation,visibility,checkpoint_id)
VALUES(aid,i,p->>'name',p->>'name',coalesce(p->>'story',''),p#>>'{puzzle,question}',ARRAY[lower(trim(p#>>'{puzzle,answer}'))],coalesce(p#>>'{puzzle,hint}',''),coalesce(nullif(p->>'evidence',''),p->>'name'),lat,lng,rad,mode,'visible',(p->>'id')::uuid);
i:=i+1;
END LOOP;
RETURN jsonb_build_object('id',aid,'checkpoints',i,'existing',false);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish(uuid,integer) TO authenticated;
COMMIT;