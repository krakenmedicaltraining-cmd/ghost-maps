BEGIN;
-- v0.9.0: immutable story event snapshots and first incorrect-answer trigger.
ALTER TABLE ghost_private.puzzles ADD COLUMN IF NOT EXISTS events jsonb DEFAULT '[]'::jsonb;
CREATE TABLE IF NOT EXISTS ghost_private.story_attempts (
 token uuid NOT NULL REFERENCES ghost_private.sessions(token) ON DELETE CASCADE,
 step integer NOT NULL,
 PRIMARY KEY(token,step)
);
ALTER TABLE ghost_private.story_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ghost_private.story_attempts FROM PUBLIC,anon,authenticated;
ALTER TABLE ghost_private.adventures ADD COLUMN IF NOT EXISTS studio_draft_id uuid, ADD COLUMN IF NOT EXISTS studio_version integer;
CREATE UNIQUE INDEX IF NOT EXISTS gm_studio_release_version ON ghost_private.adventures(studio_draft_id,studio_version);
CREATE OR REPLACE FUNCTION public.gm_studio_publish(p_draft_id uuid,p_version integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype; doc jsonb; p jsonb; aid bigint; i integer:=0; lat double precision; lng double precision; rad integer; mode text; media text; url text; ev jsonb; evs jsonb; kind text; trig text; body text; sender text; media_url text; char_data jsonb; character_id text; portrait text; asset jsonb; asset_kind text;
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
INSERT INTO ghost_private.puzzles(adventure_id,step,title,location,story,question,answers,hint,evidence,latitude,longitude,radius,activation,visibility,checkpoint_id,events)
VALUES(aid,i,p->>'name',p->>'name',coalesce(p->>'story',''),p#>>'{puzzle,question}',ARRAY[lower(trim(p#>>'{puzzle,answer}'))],coalesce(p#>>'{puzzle,hint}',''),coalesce(nullif(p->>'evidence',''),p->>'name'),lat,lng,rad,mode,'visible',(p->>'id')::uuid,evs);
i:=i+1;
END LOOP;
RETURN jsonb_build_object('id',aid,'checkpoints',i,'existing',false);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish(uuid,integer) TO authenticated;

-- v0.8.4: keep the existing discovery guard and expose only already revealed map areas.
CREATE OR REPLACE FUNCTION public.gm_play(p_action text,p_token uuid DEFAULT NULL,p_code text DEFAULT NULL,p_team text DEFAULT NULL,p_answer text DEFAULT NULL,p_step integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s ghost_private.sessions%rowtype; result jsonb; unlocked boolean; map_state jsonb; story_state jsonb;
BEGIN
IF p_action IS NULL OR p_action NOT IN ('start','resume','hint','answer') THEN RAISE EXCEPTION 'Unknown action'; END IF;
IF p_action IN ('hint','answer') THEN
SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
IF EXISTS(SELECT 1 FROM ghost_private.puzzles p JOIN ghost_private.codes c ON c.adventure_id=p.adventure_id WHERE c.code=s.code AND p.step=s.step AND p.activation='gps') AND NOT EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=s.token AND step=s.step) THEN RAISE EXCEPTION 'Discover the location first'; END IF;
END IF;
result:=public.gm_play_core_v083(p_action,p_token,p_code,p_team,p_answer,p_step);
-- A wrong answer unlocks its configured events once, never a future checkpoint.
IF p_action='answer' AND s.step=(result->>'step')::integer AND s.step<(result->>'total')::integer AND EXISTS(
 SELECT 1 FROM ghost_private.codes c JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.events)='array' THEN q.events ELSE '[]'::jsonb END) ev
 WHERE c.code=s.code AND q.step=s.step AND ev->>'trigger'='incorrect answer'
) THEN INSERT INTO ghost_private.story_attempts(token,step) VALUES(s.token,s.step) ON CONFLICT DO NOTHING; END IF;
IF jsonb_typeof(result->'puzzle')='object' THEN
unlocked:=coalesce(result#>>'{puzzle,activation}','manual')<>'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=(result->>'token')::uuid AND step=(result->>'step')::integer);
result:=jsonb_set(result,'{puzzle,discovered}',to_jsonb(unlocked));
IF NOT unlocked THEN result:=jsonb_set(jsonb_set(result,'{puzzle,story}','""'::jsonb),'{puzzle,question}','""'::jsonb); END IF;
END IF;
-- Return only completed checkpoints and a GPS checkpoint discovered in this session.
SELECT jsonb_build_object(
 'enabled',coalesce(bool_or(q.activation='gps' AND q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND q.step <= (result->>'step')::integer),false),
 'revealed',coalesce(jsonb_agg(jsonb_build_object('step',q.step,'title',q.title,'lat',q.latitude,'long',q.longitude,'radius',q.radius)
 ORDER BY q.step) FILTER (WHERE q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND
 (q.step < (result->>'step')::integer OR (q.step = (result->>'step')::integer AND d.token IS NOT NULL))), '[]'::jsonb),
 'remaining',greatest(0,(result->>'total')::integer-(result->>'step')::integer-1)
) INTO map_state
FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
LEFT JOIN ghost_private.discoveries d ON d.token=sess.token AND d.step=q.step
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND q.step <= (result->>'step')::integer;
-- Derive the archive from server progress, discovery and first wrong attempts.
-- Never send event definitions belonging to locked or future checkpoints.
SELECT coalesce(jsonb_agg(
 jsonb_build_object('id',q.step::text||':'||v.ord::text,'step',q.step,'checkpoint',q.title,
 'type',v.ev->>'type','trigger',v.ev->>'trigger','sender',v.ev->>'sender','body',v.ev->>'body','url',v.ev->>'url','character',v.ev->'character')
 ORDER BY q.step,CASE v.ev->>'trigger' WHEN 'arrival' THEN 0 WHEN 'incorrect answer' THEN 1 ELSE 2 END,v.ord
 ),'[]'::jsonb) INTO story_state
FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.events)='array' THEN q.events ELSE '[]'::jsonb END) WITH ORDINALITY AS v(ev,ord)
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND q.step<=(result->>'step')::integer
AND (
 (v.ev->>'trigger'='arrival' AND (q.step<(result->>'step')::integer OR q.activation IS DISTINCT FROM 'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries di WHERE di.token=sess.token AND di.step=q.step)))
 OR (v.ev->>'trigger'='correct answer' AND q.step<(result->>'step')::integer)
 OR (v.ev->>'trigger'='incorrect answer' AND EXISTS(SELECT 1 FROM ghost_private.story_attempts sa WHERE sa.token=sess.token AND sa.step=q.step))
);
RETURN (result #- '{puzzle,events}') || jsonb_build_object('fog',map_state,'storyEvents',story_state);
END $$;
REVOKE ALL ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) TO anon,authenticated;
COMMIT;
