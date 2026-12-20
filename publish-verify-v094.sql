BEGIN;
-- v0.9.4: verify published event counts and expose saved draft versus actual live checkpoints.
CREATE OR REPLACE FUNCTION public.gm_studio_publish_to(p_draft_id uuid,p_version integer,p_target_id bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype; doc jsonb; p jsonb; aid bigint; i integer:=0; lat double precision; lng double precision; rad integer; mode text; media text; url text; ev jsonb; evs jsonb; kind text; trig text; body text; sender text; media_url text; char_data jsonb; character_id text; portrait text; asset jsonb; asset_kind text; matches integer; has_players boolean:=false; oldp ghost_private.puzzles%rowtype; answers_list text[]; target ghost_private.adventures%rowtype; event_total integer:=0; published_total integer;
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
 -- Explicitly reapply even the same saved version if an organiser retries.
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
IF NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i AND q.events=evs) THEN RAISE EXCEPTION 'Checkpoint %: event snapshot verification failed. Changes rolled back.',i+1; END IF;
event_total:=event_total+jsonb_array_length(evs);
i:=i+1;
END LOOP;
SELECT coalesce(sum(CASE WHEN jsonb_typeof(q.events)='array' THEN jsonb_array_length(q.events) ELSE 0 END),0) INTO published_total FROM ghost_private.puzzles q WHERE q.adventure_id=aid;
IF published_total<>event_total THEN RAISE EXCEPTION 'Published event verification failed. Changes rolled back.'; END IF;
RETURN jsonb_build_object('id',aid,'version',d.version,'checkpoints',i,'event_count',published_total,'existing',false,'updated',target.id IS NOT NULL,'players_started',has_players);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) TO authenticated;



CREATE OR REPLACE FUNCTION public.gm_studio_release_audit(p_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a ghost_private.adventures%rowtype; d public.gm_studio_drafts%rowtype; points jsonb; changed boolean; live_count integer; draft_count integer; teams_count integer; safe_test boolean;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
SELECT * INTO a FROM ghost_private.adventures WHERE id=p_id;
IF NOT FOUND THEN RAISE EXCEPTION 'Release not found'; END IF;
SELECT * INTO d FROM public.gm_studio_drafts WHERE id=a.studio_draft_id AND owner_id=auth.uid();
IF NOT FOUND THEN RAISE EXCEPTION 'Open or import the linked draft first'; END IF;
WITH dp AS (
 SELECT (ord-1)::integer AS st,pt FROM jsonb_array_elements(CASE WHEN jsonb_typeof(d.document->'locations')='array' THEN d.document->'locations' ELSE '[]'::jsonb END) WITH ORDINALITY AS x(pt,ord)
), lp AS (SELECT * FROM ghost_private.puzzles WHERE adventure_id=p_id), comparison AS (
 SELECT coalesce(dp.st,lp.step) AS st,dp.pt,lp.title,lp.checkpoint_id,lp.activation,lp.latitude,lp.longitude,lp.radius,lp.events,
  CASE WHEN jsonb_typeof(dp.pt->'events')='array' THEN jsonb_array_length(dp.pt->'events') ELSE 0 END AS draft_events,
  CASE WHEN jsonb_typeof(lp.events)='array' THEN jsonb_array_length(lp.events) ELSE 0 END AS live_events,
  dp.st IS NULL OR lp.step IS NULL OR lp.checkpoint_id::text IS DISTINCT FROM (dp.pt->>'id')
   OR lp.activation IS DISTINCT FROM coalesce(dp.pt->>'activation','manual')
   OR (lp.activation='gps' AND (
     lp.latitude IS DISTINCT FROM CASE WHEN jsonb_typeof(dp.pt->'lat')='number' THEN (dp.pt->>'lat')::double precision END
     OR lp.longitude IS DISTINCT FROM CASE WHEN jsonb_typeof(dp.pt->'long')='number' THEN (dp.pt->>'long')::double precision END
     OR lp.radius IS DISTINCT FROM CASE WHEN jsonb_typeof(dp.pt->'radius')='number' THEN (dp.pt->>'radius')::double precision END
   )) AS route_changed
 FROM dp FULL JOIN lp ON lp.step=dp.st
)
SELECT coalesce(jsonb_agg(jsonb_build_object('step',st,'draft_checkpoint',pt->>'name','live_checkpoint',title,'draft_activation',pt->>'activation','live_activation',activation,
 'draft_events',draft_events,'live_events',live_events,'route_changed',route_changed,
 'draft_triggers',(SELECT coalesce(string_agg((e->>'trigger')||' / '||(e->>'type'),', '),'') FROM jsonb_array_elements(CASE WHEN jsonb_typeof(pt->'events')='array' THEN pt->'events' ELSE '[]'::jsonb END) e),
 'live_triggers',(SELECT coalesce(string_agg((e->>'trigger')||' / '||(e->>'type'),', '),'') FROM jsonb_array_elements(CASE WHEN jsonb_typeof(events)='array' THEN events ELSE '[]'::jsonb END) e)
 ) ORDER BY st),'[]'::jsonb),coalesce(bool_or(route_changed),false),coalesce(sum(live_events),0),coalesce(sum(draft_events),0)
 INTO points,changed,live_count,draft_count FROM comparison;
SELECT count(*) INTO teams_count FROM ghost_private.sessions s JOIN ghost_private.codes c ON c.code=s.code WHERE c.adventure_id=p_id;
safe_test:=a.archived_at IS NULL AND NOT EXISTS(SELECT 1 FROM public.gm_catalogue WHERE game_id=p_id)
 AND NOT EXISTS(SELECT 1 FROM public.gm_test_fulfilments f WHERE f.adventure_id=p_id OR EXISTS(SELECT 1 FROM ghost_private.codes c WHERE c.adventure_id=p_id AND c.code=f.access_code));
RETURN jsonb_build_object('id',p_id,'live_version',a.studio_version,'draft_version',d.version,'live_events',live_count,'draft_events',draft_count,'route_changed',changed,'teams',teams_count,'can_reset',safe_test,'checkpoints',points);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_release_audit(bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_release_audit(bigint) TO authenticated;

-- Optional test-only reset. Existing issued codes are retained and become reusable.
-- Everything is transactional: if publication fails, all original progress is restored.
CREATE OR REPLACE FUNCTION public.gm_studio_publish_test_reset(p_draft_id uuid,p_version integer,p_target_id bigint,p_confirmation text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a ghost_private.adventures%rowtype; d public.gm_studio_drafts%rowtype; removed integer; result jsonb;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
IF p_confirmation IS DISTINCT FROM ('RESET '||p_target_id::text) THEN RAISE EXCEPTION 'Confirmation does not match the game ID'; END IF;
SELECT * INTO d FROM public.gm_studio_drafts WHERE id=p_draft_id AND owner_id=auth.uid() AND version=p_version FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Save and reopen the latest draft first'; END IF;
SELECT * INTO a FROM ghost_private.adventures WHERE id=p_target_id AND studio_draft_id=d.id AND archived_at IS NULL FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Release is not linked to this draft or is archived'; END IF;
LOCK TABLE public.gm_catalogue,public.gm_order_items,public.gm_test_fulfilments,
 ghost_private.codes,ghost_private.sessions,ghost_private.discoveries,ghost_private.story_attempts IN SHARE ROW EXCLUSIVE MODE;
IF EXISTS(SELECT 1 FROM public.gm_catalogue WHERE game_id=p_target_id)
 OR EXISTS(SELECT 1 FROM public.gm_test_fulfilments f WHERE f.adventure_id=p_target_id OR EXISTS(SELECT 1 FROM ghost_private.codes c WHERE c.adventure_id=p_target_id AND c.code=f.access_code))
 THEN RAISE EXCEPTION 'This game is linked to business records. Test reset is not available.'; END IF;
-- Reject unexpected dependent tables rather than cascading into unknown records.
IF EXISTS(
 SELECT 1 FROM pg_catalog.pg_constraint con
 WHERE con.contype='f' AND con.confrelid IN ('ghost_private.sessions'::regclass,'ghost_private.discoveries'::regclass,'ghost_private.story_attempts'::regclass)
 AND con.conrelid NOT IN ('ghost_private.discoveries'::regclass,'ghost_private.story_attempts'::regclass)
) THEN RAISE EXCEPTION 'Unexpected session dependencies. Reset blocked to protect records.'; END IF;
DELETE FROM ghost_private.story_attempts t USING ghost_private.sessions s,ghost_private.codes c WHERE t.token=s.token AND s.code=c.code AND c.adventure_id=p_target_id;
DELETE FROM ghost_private.discoveries di USING ghost_private.sessions s,ghost_private.codes c WHERE di.token=s.token AND s.code=c.code AND c.adventure_id=p_target_id;
DELETE FROM ghost_private.sessions s USING ghost_private.codes c WHERE s.code=c.code AND c.adventure_id=p_target_id;
GET DIAGNOSTICS removed=ROW_COUNT;
result:=public.gm_studio_publish_to(p_draft_id,p_version,p_target_id);
RETURN result||jsonb_build_object('reset_teams',removed);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish_test_reset(uuid,integer,bigint,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish_test_reset(uuid,integer,bigint,text) TO authenticated;
COMMIT;

-- Read-only SQL editor diagnostic: compare every saved checkpoint to the actual live row.
SELECT a.id AS game_id,a.title AS adventure,a.studio_version AS live_version,d.version AS saved_draft_version,
 (x.ord-1) AS draft_step,x.pt->>'name' AS draft_checkpoint,p.title AS published_checkpoint,
 x.pt->>'activation' AS draft_activation,p.activation AS published_activation,
 CASE WHEN jsonb_typeof(x.pt->'events')='array' THEN jsonb_array_length(x.pt->'events') ELSE 0 END AS draft_events,
 CASE WHEN jsonb_typeof(p.events)='array' THEN jsonb_array_length(p.events) ELSE 0 END AS published_events
FROM ghost_private.adventures a JOIN public.gm_studio_drafts d ON d.id=a.studio_draft_id
CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(d.document->'locations')='array' THEN d.document->'locations' ELSE '[]'::jsonb END) WITH ORDINALITY AS x(pt,ord)
LEFT JOIN ghost_private.puzzles p ON p.adventure_id=a.id AND p.step=x.ord-1
ORDER BY a.id DESC,x.ord;
