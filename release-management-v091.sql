BEGIN;
-- v0.9.1: same-ID publishing and safe release management.
ALTER TABLE ghost_private.adventures ADD COLUMN IF NOT EXISTS archived_at timestamptz;
CREATE OR REPLACE FUNCTION public.gm_studio_publish_to(p_draft_id uuid,p_version integer,p_target_id bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype; doc jsonb; p jsonb; aid bigint; i integer:=0; lat double precision; lng double precision; rad integer; mode text; media text; url text; ev jsonb; evs jsonb; kind text; trig text; body text; sender text; media_url text; char_data jsonb; character_id text; portrait text; asset jsonb; asset_kind text; matches integer; has_players boolean:=false; oldp ghost_private.puzzles%rowtype; answers_list text[]; target ghost_private.adventures%rowtype;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
SELECT * INTO d FROM public.gm_studio_drafts WHERE id=p_draft_id AND owner_id=auth.uid() FOR UPDATE;
IF NOT FOUND OR d.version IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'Save and reopen the latest draft first'; END IF;
-- Choose the existing release, never silently make duplicate game IDs.
IF p_target_id IS NULL THEN
 SELECT count(*),min(id) INTO matches,aid FROM ghost_private.adventures WHERE studio_draft_id=d.id AND archived_at IS NULL;
 IF matches>1 THEN RAISE EXCEPTION 'Multiple releases exist for this draft. Select one to update in Publishing.'; END IF;
 ELSE aid:=p_target_id;
END IF;
IF aid IS NOT NULL THEN
 SELECT * INTO target FROM ghost_private.adventures a WHERE a.id=aid AND a.studio_draft_id=d.id AND a.archived_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Release is not linked to this draft or is archived'; END IF;
 IF target.studio_version=d.version THEN RETURN jsonb_build_object('id',aid,'existing',true,'updated',false); END IF;
 IF EXISTS(SELECT 1 FROM ghost_private.adventures a WHERE a.studio_draft_id=d.id AND a.studio_version=d.version AND a.id<>aid) THEN RAISE EXCEPTION 'This version belongs to a different release. Save the draft again first.'; END IF;
 -- Prevent a new redemption or progress update during the migration.
 LOCK TABLE ghost_private.codes,ghost_private.sessions IN SHARE ROW EXCLUSIVE MODE;
 SELECT EXISTS(SELECT 1 FROM ghost_private.sessions ss JOIN ghost_private.codes c ON c.code=ss.code WHERE c.adventure_id=aid) INTO has_players;
ELSE
 -- Archiving a release must not create another game accidentally.
 IF EXISTS(SELECT 1 FROM ghost_private.adventures a WHERE a.studio_draft_id=d.id) THEN RAISE EXCEPTION 'Restore an archived release or save a separate draft copy before publishing'; END IF;
END IF;
doc:=d.document;
IF coalesce(trim(doc->>'title'),'')='' OR coalesce(trim(doc->>'town'),'')='' THEN RAISE EXCEPTION 'Title and town required'; END IF;
IF coalesce(jsonb_typeof(doc->'locations'),'')<>'array' OR jsonb_array_length(doc->'locations')=0 THEN RAISE EXCEPTION 'Add checkpoints first'; END IF;
IF coalesce((doc#>>'{timeline,enabled}')::boolean,false) THEN RAISE EXCEPTION 'Branching gameplay is not supported yet'; END IF;
media:=coalesce(doc#>>'{timeline,introMediaType}','none'); url:=coalesce(doc#>>'{timeline,introMediaUrl}','');
IF media NOT IN ('none','audio','video') OR (media<>'none' AND url NOT LIKE 'https://%') THEN RAISE EXCEPTION 'Invalid introduction media'; END IF;
IF aid IS NULL THEN
 INSERT INTO ghost_private.adventures(title,town,description,organisation,briefing,intro_media_type,intro_media_url,published,studio_draft_id,studio_version)
 VALUES(doc->>'title',doc->>'town',coalesce(doc->>'description',''),coalesce(doc#>>'{identity,organisation}',''),coalesce(doc#>>'{identity,briefing}',''),media,url,true,d.id,d.version) RETURNING id INTO aid;
ELSE
 IF has_players AND jsonb_array_length(doc->'locations')<>(SELECT count(*) FROM ghost_private.puzzles q WHERE q.adventure_id=aid) THEN RAISE EXCEPTION 'Players have started. Keep the same checkpoint count or save a separate draft copy.'; END IF;
 UPDATE ghost_private.adventures SET title=doc->>'title',town=doc->>'town',description=coalesce(doc->>'description',''),organisation=coalesce(doc#>>'{identity,organisation}',''),briefing=coalesce(doc#>>'{identity,briefing}',''),intro_media_type=media,intro_media_url=url,published=true,studio_version=d.version WHERE id=aid;
 IF NOT has_players THEN DELETE FROM ghost_private.puzzles WHERE adventure_id=aid; END IF;
END IF;
FOR p IN SELECT value FROM jsonb_array_elements(doc->'locations') LOOP
IF coalesce(trim(p->>'name'),'')='' OR coalesce(trim(p#>>'{puzzle,question}'),'')='' OR coalesce(trim(p#>>'{puzzle,answer}'),'')='' THEN RAISE EXCEPTION 'Checkpoint % needs name, question and answer',i+1; END IF;
IF coalesce(p#>>'{puzzle,assetId}','')<>'' THEN RAISE EXCEPTION 'Checkpoint % uses an unsupported puzzle asset',i+1; END IF;
evs:='[]'::jsonb;
IF coalesce(jsonb_typeof(coalesce(p->'events','[]'::jsonb)),'')<>'array' THEN RAISE EXCEPTION 'Invalid events at checkpoint %',i+1; END IF;
IF jsonb_array_length(coalesce(p->'events','[]'::jsonb))>20 THEN RAISE EXCEPTION 'Maximum 20 events per checkpoint'; END IF;
FOR ev IN SELECT value FROM jsonb_array_elements(coalesce(p->'events','[]'::jsonb)) LOOP
  kind:=coalesce(ev->>'type',''); trig:=coalesce(ev->>'trigger',''); body:=trim(coalesce(ev->>'body','')); sender:=trim(coalesce(ev->>'sender','')); media_url:=trim(coalesce(ev->>'url',''));
  IF trig NOT IN ('arrival','correct answer','incorrect answer') OR kind NOT IN ('message','simulated call','audio','image','video','voicemail','evidence unlocked','unknown contact','warning') THEN RAISE EXCEPTION 'Unsupported event at checkpoint %: % / %',i+1,trig,kind; END IF;
  IF coalesce(nullif(ev->>'delay',''),'0')::numeric<>0 THEN RAISE EXCEPTION 'Timed events are not supported yet (checkpoint %)',i+1; END IF;
  IF coalesce(ev->>'assetId','')<>'' THEN
    SELECT a.payload,a.kind INTO asset,asset_kind FROM public.gm_studio_assets a WHERE a.id=(ev->>'assetId')::uuid AND a.owner_id=d.owner_id;
    IF NOT FOUND OR coalesce(asset->>'externalUrl','')='' THEN RAISE EXCEPTION 'Checkpoint %: use a public HTTPS media link, not a private uploaded asset',i+1; END IF;
    IF (kind IN ('audio','voicemail','simulated call') AND asset_kind<>'audio') OR (kind='video' AND asset_kind<>'video') OR (kind='image' AND asset_kind<>'image') THEN RAISE EXCEPTION 'Checkpoint %: asset type does not match event',i+1; END IF;
    media_url:=trim(asset->>'externalUrl');
  END IF;
  IF media_url<>'' AND (media_url !~ '^https://[^/@[:space:]]+([/?#]|$)' OR length(media_url)>2048) THEN RAISE EXCEPTION 'Checkpoint %: use a valid HTTPS media link',i+1; END IF;
  IF kind IN ('audio','image','video','voicemail') AND media_url='' THEN RAISE EXCEPTION 'Checkpoint %: % needs a media URL',i+1,kind; END IF;
  IF body='' AND media_url='' THEN RAISE EXCEPTION 'Checkpoint %: event needs a message or media',i+1; END IF;
  IF length(body)>10000 OR length(sender)>120 THEN RAISE EXCEPTION 'Event text too long at checkpoint %',i+1; END IF;
  char_data:=NULL; character_id:=coalesce(ev->>'characterId','');
  IF character_id<>'' THEN
    SELECT value INTO char_data FROM jsonb_array_elements(coalesce(doc->'characters','[]'::jsonb)) WHERE value->>'id'=character_id LIMIT 1;
    IF NOT FOUND OR coalesce(trim(char_data->>'name'),'')='' THEN RAISE EXCEPTION 'Checkpoint %: select an existing character',i+1; END IF;
    sender:=left(trim(char_data->>'name'),120);
    portrait:=trim(coalesce(char_data->>'avatar',''));
    IF portrait !~ '^https://[^/@[:space:]]+([/?#]|$)' OR length(portrait)>2048 THEN portrait:=''; END IF;
    char_data:=jsonb_build_object('id',character_id,'name',sender,'role',left(coalesce(char_data->>'role',''),120),'avatar',portrait);
  END IF;
  evs:=evs||jsonb_build_array(jsonb_build_object('type',kind,'trigger',trig,'sender',coalesce(nullif(sender,''),'Unknown'),'body',body,'url',media_url,'character',char_data));
END LOOP;
IF coalesce(p#>>'{puzzle,type}','text') NOT IN ('text','numeric lock','cipher','observation') THEN RAISE EXCEPTION 'Unsupported puzzle type'; END IF;
IF coalesce(doc->'maps'->((p->>'floor')::integer)->>'mode','')<>'gps' THEN RAISE EXCEPTION 'Only outdoor maps are supported in this release'; END IF;
mode:=coalesce(p->>'activation','manual'); IF mode NOT IN ('manual','gps') OR coalesce(p->>'visibility','visible')<>'visible' THEN RAISE EXCEPTION 'Unsupported activation or hidden checkpoint'; END IF;
lat:=(p->>'lat')::double precision; lng:=(p->>'long')::double precision; rad:=coalesce((p->>'radius')::integer,30);
IF lat IS NULL OR lng IS NULL OR NOT(lat BETWEEN -90 AND 90 AND lng BETWEEN -180 AND 180 AND rad BETWEEN 5 AND 1000) THEN RAISE EXCEPTION 'Invalid coordinates or radius at checkpoint %',i+1; END IF;
IF has_players THEN
 SELECT * INTO oldp FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i;
 IF NOT FOUND OR oldp.checkpoint_id IS DISTINCT FROM (p->>'id')::uuid THEN RAISE EXCEPTION 'Players have started. Keep checkpoint order and identity unchanged (checkpoint %).',i+1; END IF;
 IF oldp.activation IS DISTINCT FROM mode OR (mode='gps' AND (oldp.latitude IS DISTINCT FROM lat OR oldp.longitude IS DISTINCT FROM lng OR oldp.radius IS DISTINCT FROM rad)) THEN RAISE EXCEPTION 'Players have started. GPS activation, coordinates and radius cannot change (checkpoint %).',i+1; END IF;
END IF;
answers_list:=ARRAY(SELECT DISTINCT lower(trim(x)) FROM regexp_split_to_table(p#>>'{puzzle,answer}',E'\\r?\\n') x WHERE trim(x)<>'');
IF cardinality(answers_list)=0 THEN RAISE EXCEPTION 'Checkpoint % needs an answer',i+1; END IF;
INSERT INTO ghost_private.puzzles(adventure_id,step,title,location,story,question,answers,hint,evidence,latitude,longitude,radius,activation,visibility,checkpoint_id,events)
VALUES(aid,i,p->>'name',coalesce(nullif(p->>'locationLabel',''),p->>'name'),coalesce(p->>'story',''),p#>>'{puzzle,question}',answers_list,coalesce(p#>>'{puzzle,hint}',''),coalesce(nullif(p->>'evidence',''),p->>'name'),lat,lng,rad,mode,'visible',(p->>'id')::uuid,evs)
ON CONFLICT(adventure_id,step) DO UPDATE SET title=excluded.title,location=excluded.location,story=excluded.story,question=excluded.question,answers=excluded.answers,hint=excluded.hint,evidence=excluded.evidence,latitude=excluded.latitude,longitude=excluded.longitude,radius=excluded.radius,activation=excluded.activation,visibility=excluded.visibility,checkpoint_id=excluded.checkpoint_id,events=excluded.events;
i:=i+1;
END LOOP;
RETURN jsonb_build_object('id',aid,'checkpoints',i,'existing',false,'updated',target.id IS NOT NULL,'players_started',has_players);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) TO authenticated;


-- Keep old callers working, but no more duplicate releases on ordinary publication.
CREATE OR REPLACE FUNCTION public.gm_studio_publish(p_draft_id uuid,p_version integer)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 SELECT public.gm_studio_publish_to(p_draft_id,p_version,NULL::bigint)
$$;
REVOKE ALL ON FUNCTION public.gm_studio_publish(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish(uuid,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.gm_studio_releases(p_action text DEFAULT 'list',p_id bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a ghost_private.adventures%rowtype; codes_count integer; teams_count integer; listing_count integer; draft_id uuid; doc jsonb; ref record; referenced boolean;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
IF p_action='list' THEN
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
 'id',a1.id,'title',a1.title,'town',a1.town,'published',a1.published,'archived',a1.archived_at IS NOT NULL,
 'draft_id',a1.studio_draft_id,'version',a1.studio_version,
 'can_open',EXISTS(SELECT 1 FROM public.gm_studio_drafts d WHERE d.id=a1.studio_draft_id AND d.owner_id=auth.uid()),
 'codes',(SELECT count(*) FROM ghost_private.codes c WHERE c.adventure_id=a1.id),
 'teams',(SELECT count(*) FROM ghost_private.sessions ss JOIN ghost_private.codes c ON c.code=ss.code WHERE c.adventure_id=a1.id),
 'listings',(SELECT count(*) FROM public.gm_catalogue l WHERE l.game_id=a1.id)
 ) ORDER BY a1.archived_at IS NOT NULL,a1.id DESC) FROM ghost_private.adventures a1 WHERE a1.published OR a1.archived_at IS NOT NULL),'[]'::jsonb);
END IF;
SELECT * INTO a FROM ghost_private.adventures WHERE id=p_id FOR UPDATE;
IF NOT FOUND OR NOT (a.published OR a.archived_at IS NOT NULL) THEN RAISE EXCEPTION 'Published adventure not found'; END IF;
IF p_action='archive' THEN
 UPDATE ghost_private.adventures SET archived_at=coalesce(archived_at,now()) WHERE id=p_id;
 -- Do not revoke codes, delete purchase records or reset progress.
 UPDATE public.gm_catalogue SET status='unavailable',test_checkout_enabled=false,updated_at=now() WHERE game_id=p_id;
ELSIF p_action='restore' THEN
 UPDATE ghost_private.adventures SET archived_at=NULL,published=true WHERE id=p_id;
ELSIF p_action='delete' THEN
 LOCK TABLE ghost_private.codes,ghost_private.sessions IN SHARE ROW EXCLUSIVE MODE;
 LOCK TABLE public.gm_catalogue IN SHARE ROW EXCLUSIVE MODE;
 SELECT count(*) INTO codes_count FROM ghost_private.codes WHERE adventure_id=p_id;
 SELECT count(*) INTO listing_count FROM public.gm_catalogue WHERE game_id=p_id;
 IF codes_count>0 OR listing_count>0 THEN RAISE EXCEPTION 'This game has codes or a catalogue link. Archive instead to protect purchases and progress.'; END IF;
 -- Extra conservative check for direct business/order references, even if not foreign keys.
 FOR ref IN SELECT table_schema,table_name,column_name FROM information_schema.columns
 WHERE table_schema IN ('public','ghost_private') AND column_name IN ('game_id','adventure_id','game_id_snapshot','adventure_id_snapshot')
 AND data_type IN ('smallint','integer','bigint') AND NOT(table_schema='ghost_private' AND table_name IN ('puzzles','codes')) LOOP
   EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I WHERE %I=$1)',ref.table_schema,ref.table_name,ref.column_name) INTO referenced USING p_id;
   IF referenced THEN RAISE EXCEPTION 'This game has related business records. Archive instead.'; END IF;
 END LOOP;
 DELETE FROM ghost_private.puzzles WHERE adventure_id=p_id;
 DELETE FROM ghost_private.adventures WHERE id=p_id;
ELSIF p_action='adopt' THEN
 IF a.studio_draft_id IS NOT NULL THEN RAISE EXCEPTION 'This release is already linked to a draft'; END IF;
 IF a.archived_at IS NOT NULL THEN RAISE EXCEPTION 'Restore this game before opening it in Studio'; END IF;
 UPDATE ghost_private.puzzles SET checkpoint_id=gen_random_uuid() WHERE adventure_id=p_id AND checkpoint_id IS NULL;
 SELECT jsonb_build_object('title',a.title,'town',a.town,'description',a.description,'schemaVersion',1,
 'identity',jsonb_build_object('organisation',a.organisation,'briefing',a.briefing),
 'timeline',jsonb_build_object('enabled',false,'introMediaType',coalesce(a.intro_media_type,'none'),'introMediaUrl',coalesce(a.intro_media_url,'')),
 'maps',jsonb_build_array(jsonb_build_object('name','Outdoor map','mode','gps','width',1000,'height',1000)),
 'locations',coalesce(jsonb_agg(jsonb_build_object('id',q.checkpoint_id,'name',q.title,'locationLabel',q.location,'floor',0,'lat',q.latitude,'long',q.longitude,
 'radius',q.radius,'activation',coalesce(q.activation,'manual'),'visibility',coalesce(q.visibility,'visible'),'story',q.story,'evidence',q.evidence,
 'puzzle',jsonb_build_object('type','text','question',q.question,'answer',array_to_string(q.answers,E'\n'),'hint',q.hint),
 'events',coalesce(q.events,'[]'::jsonb)) ORDER BY q.step),'[]'::jsonb)) INTO doc FROM ghost_private.puzzles q WHERE q.adventure_id=p_id;
 INSERT INTO public.gm_studio_drafts(owner_id,title,document) VALUES(auth.uid(),a.title,doc) RETURNING id INTO draft_id;
 UPDATE ghost_private.adventures SET studio_draft_id=draft_id,studio_version=0 WHERE id=p_id;
 RETURN jsonb_build_object('id',p_id,'draft_id',draft_id);
ELSE RAISE EXCEPTION 'Unknown release action'; END IF;
RETURN jsonb_build_object('ok',true,'id',p_id);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_releases(text,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_releases(text,bigint) TO authenticated;

-- Archived games remain published internally for existing players/fulfilments, but
-- are blocked from manual code issuance and new public catalogue listings.
DO $$
BEGIN
 IF to_regprocedure('public.gm_admin_core_v091(text,jsonb)') IS NULL THEN
  ALTER FUNCTION public.gm_admin(text,jsonb) RENAME TO gm_admin_core_v091;
 END IF;
END $$;
REVOKE ALL ON FUNCTION public.gm_admin_core_v091(text,jsonb) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.gm_admin(action text,payload jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
 IF action IN ('code','save','publish') THEN
  PERFORM 1 FROM ghost_private.adventures WHERE id=(payload->>'id')::bigint FOR UPDATE;
  IF EXISTS(SELECT 1 FROM ghost_private.adventures WHERE id=(payload->>'id')::bigint AND archived_at IS NOT NULL) THEN RAISE EXCEPTION 'This adventure is archived. Restore it in Creator Studio first.'; END IF;
 END IF;
 RETURN public.gm_admin_core_v091(action,payload);
END $$;
REVOKE ALL ON FUNCTION public.gm_admin(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_admin(text,jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.gm_guard_archived_catalogue() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.game_id IS NOT NULL AND (NEW.status IN ('coming_soon','preview') OR NEW.test_checkout_enabled) THEN
  PERFORM 1 FROM ghost_private.adventures WHERE id=NEW.game_id FOR SHARE;
  IF EXISTS(SELECT 1 FROM ghost_private.adventures WHERE id=NEW.game_id AND archived_at IS NOT NULL) THEN
   RAISE EXCEPTION 'Restore the archived game before publishing its listing or enabling checkout.';
  END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.gm_guard_archived_catalogue() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS gm_guard_archived_catalogue ON public.gm_catalogue;
CREATE TRIGGER gm_guard_archived_catalogue BEFORE INSERT OR UPDATE OF game_id,status,test_checkout_enabled ON public.gm_catalogue FOR EACH ROW EXECUTE FUNCTION public.gm_guard_archived_catalogue();
COMMIT;
