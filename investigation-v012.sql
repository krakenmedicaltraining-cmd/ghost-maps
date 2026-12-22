BEGIN;
-- Requires game-experience-v011.sql. Extends existing puzzle/event/session storage.
ALTER TABLE ghost_private.puzzles ADD COLUMN IF NOT EXISTS ending_title text NOT NULL DEFAULT '', ADD COLUMN IF NOT EXISTS ending_text text NOT NULL DEFAULT '';
ALTER TABLE ghost_private.sessions ADD COLUMN IF NOT EXISTS case_board jsonb NOT NULL DEFAULT '{"items":{},"contacts":{}}'::jsonb, ADD COLUMN IF NOT EXISTS ending_snapshot jsonb;

CREATE OR REPLACE FUNCTION public.gm_studio_publish_to(p_draft_id uuid,p_version integer,p_target_id bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype; doc jsonb; p jsonb; aid bigint; i integer:=0; lat double precision; lng double precision; rad integer; mode text; media text; url text; ev jsonb; evs jsonb; kind text; trig text; body text; sender text; media_url text; media_kind text; media_source text; drive_file boolean; char_data jsonb; character_id text; portrait text; asset jsonb; asset_kind text; matches integer; has_players boolean:=false; oldp ghost_private.puzzles%rowtype; answers_list text[]; target ghost_private.adventures%rowtype; event_total integer:=0; published_total integer; decision_catalog jsonb:='{}'::jsonb; decision_key text; choices jsonb; choice jsonb; choice_key text; condition_data jsonb; cond_decision text; cond_choice text; route_data jsonb; edge jsonb; from_step integer; to_step integer; route_decision jsonb; group_row record; reachable_count integer; delay_seconds integer; delay_value text; visit_mode boolean; options_list text[]; question_text text; visual text; award boolean;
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
visual:=coalesce(nullif(doc#>>'{identity,visualTheme}',''),'classic');
IF visual NOT IN ('classic','old-school','military','corporate','calming','paranormal','treasure','spy') THEN RAISE EXCEPTION 'Unsupported game appearance'; END IF;
award:=coalesce((doc#>>'{identity,certificateEnabled}')::boolean,true);
IF coalesce(trim(doc->>'title'),'')='' OR coalesce(trim(doc->>'town'),'')='' THEN RAISE EXCEPTION 'Title and town required'; END IF;
IF coalesce(jsonb_typeof(doc->'locations'),'')<>'array' OR jsonb_array_length(doc->'locations')=0 THEN RAISE EXCEPTION 'Add checkpoints first'; END IF;
-- Route validation runs against the saved checkpoint and decision snapshots below.
media:=coalesce(doc#>>'{timeline,introMediaType}','none'); url:=coalesce(doc#>>'{timeline,introMediaUrl}','');
IF media NOT IN ('none','audio','video') OR (media<>'none' AND url NOT LIKE 'https://%') THEN RAISE EXCEPTION 'Invalid introduction media'; END IF;
IF aid IS NULL THEN
 INSERT INTO ghost_private.adventures(title,town,description,organisation,briefing,intro_media_type,intro_media_url,published,studio_draft_id,studio_version,visual_theme,certificate_enabled)
 VALUES(doc->>'title',doc->>'town',coalesce(doc->>'description',''),coalesce(doc#>>'{identity,organisation}',''),coalesce(doc#>>'{identity,briefing}',''),media,url,true,d.id,d.version,visual,award) RETURNING id INTO aid;
ELSE
 IF has_players AND jsonb_array_length(doc->'locations')<>(SELECT count(*) FROM ghost_private.puzzles q WHERE q.adventure_id=aid) THEN RAISE EXCEPTION 'Players have started. Keep the same checkpoint count or save a separate draft copy.'; END IF;
 UPDATE ghost_private.adventures SET title=doc->>'title',town=doc->>'town',description=coalesce(doc->>'description',''),organisation=coalesce(doc#>>'{identity,organisation}',''),briefing=coalesce(doc#>>'{identity,briefing}',''),intro_media_type=media,intro_media_url=url,published=true,studio_version=d.version,visual_theme=visual,certificate_enabled=award WHERE id=aid;
 IF NOT has_players THEN DELETE FROM ghost_private.puzzles WHERE adventure_id=aid; END IF;
END IF;
FOR p IN SELECT value FROM jsonb_array_elements(doc->'locations') LOOP
visit_mode:=coalesce(p#>>'{puzzle,type}','text')='visit'; options_list:=NULL;
question_text:=trim(coalesce(p#>>'{puzzle,question}',''));
IF visit_mode AND question_text='' THEN question_text:='Explore this location, then confirm your visit.'; END IF;
IF coalesce(trim(p->>'name'),'')='' OR question_text='' OR (NOT visit_mode AND coalesce(trim(p#>>'{puzzle,answer}'),'')='') THEN RAISE EXCEPTION 'Checkpoint % needs name, question and answer (or Confirm visit)',i+1; END IF;
IF coalesce(p#>>'{puzzle,assetId}','')<>'' THEN RAISE EXCEPTION 'Checkpoint % uses an unsupported puzzle asset',i+1; END IF;
evs:='[]'::jsonb;
IF coalesce(jsonb_typeof(coalesce(p->'events','[]'::jsonb)),'')<>'array' THEN RAISE EXCEPTION 'Invalid events at checkpoint %',i+1; END IF;
IF jsonb_array_length(coalesce(p->'events','[]'::jsonb))>20 THEN RAISE EXCEPTION 'Maximum 20 events per checkpoint'; END IF;
FOR ev IN SELECT value FROM jsonb_array_elements(coalesce(p->'events','[]'::jsonb)) LOOP
  kind:=coalesce(ev->>'type',''); trig:=coalesce(ev->>'trigger',''); body:=trim(coalesce(ev->>'body','')); sender:=trim(coalesce(ev->>'sender','')); media_url:=trim(coalesce(ev->>'url',''));
  IF trig NOT IN ('arrival','correct answer','incorrect answer') OR kind NOT IN ('message','simulated call','audio','image','video','voicemail','evidence unlocked','unknown contact','warning','decision') THEN RAISE EXCEPTION 'Unsupported event at checkpoint %: % / %',i+1,trig,kind; END IF;
  condition_data:=NULL; decision_key:=NULL; choices:=NULL;
  IF coalesce(ev#>>'{condition,decisionId}','')<>'' OR coalesce(ev#>>'{condition,choiceId}','')<>'' THEN
    cond_decision:=ev#>>'{condition,decisionId}'; cond_choice:=ev#>>'{condition,choiceId}';
    IF cond_decision IS NULL OR cond_choice IS NULL OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(decision_catalog->cond_decision,'[]'::jsonb)) o WHERE o->>'id'=cond_choice) THEN RAISE EXCEPTION 'Checkpoint %: event condition must reference a choice from an earlier decision',i+1; END IF;
    condition_data:=jsonb_build_object('decisionId',cond_decision,'choiceId',cond_choice);
  END IF;
  IF kind='decision' THEN
    decision_key:=coalesce(ev->>'decisionId','');
    IF decision_key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR decision_catalog ? decision_key THEN RAISE EXCEPTION 'Checkpoint %: decision ID is missing or duplicated; recreate the decision',i+1; END IF;
    IF body='' THEN RAISE EXCEPTION 'Checkpoint %: decision needs a question',i+1; END IF;
    IF jsonb_typeof(ev->'choices') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Checkpoint %: add 2 to 4 decision choices',i+1; END IF;
    IF jsonb_array_length(ev->'choices') NOT BETWEEN 2 AND 4 THEN RAISE EXCEPTION 'Checkpoint %: add 2 to 4 decision choices',i+1; END IF;
    choices:='[]'::jsonb;
    FOR choice IN SELECT value FROM jsonb_array_elements(ev->'choices') LOOP
      choice_key:=coalesce(choice->>'id','');
      IF choice_key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR EXISTS(SELECT 1 FROM jsonb_array_elements(choices) o WHERE o->>'id'=choice_key) THEN RAISE EXCEPTION 'Checkpoint %: invalid or duplicated choice ID',i+1; END IF;
      IF length(trim(coalesce(choice->>'label',''))) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'Checkpoint %: each choice needs text (1–160 characters)',i+1; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_array_elements(choices) o WHERE lower(o->>'label')=lower(trim(choice->>'label'))) THEN RAISE EXCEPTION 'Checkpoint %: choices must have different labels',i+1; END IF;
      choices:=choices||jsonb_build_array(jsonb_build_object('id',choice_key,'label',trim(choice->>'label')));
    END LOOP;
    decision_catalog:=jsonb_set(decision_catalog,ARRAY[decision_key],choices,true);
    -- Decisions are text prompts; attach media to a separate conditional event.
    media_url:='';
  END IF;
  media_source:=coalesce(nullif(ev->>'mediaSource',''),'url');
  IF media_source NOT IN ('url','drive','r2') THEN RAISE EXCEPTION 'Checkpoint %: choose a supported media source',i+1; END IF;
  media_kind:=CASE WHEN kind='simulated call' THEN coalesce(nullif(ev->>'mediaKind',''),'audio') WHEN kind IN ('audio','voicemail') THEN 'audio' WHEN kind IN ('video','image') THEN kind ELSE 'link' END;
  IF kind='simulated call' AND media_kind NOT IN ('audio','video') THEN RAISE EXCEPTION 'Checkpoint %: choose audio or video for a simulated call',i+1; END IF;
  delay_value:=coalesce(nullif(ev->>'delay',''),nullif(ev->>'delaySeconds',''),'0');
  IF delay_value !~ '^[0-9]{1,5}$' THEN RAISE EXCEPTION 'Checkpoint %: delay must be a whole number of seconds (0 to 86400)',i+1; END IF;
  delay_seconds:=delay_value::integer;
  IF delay_seconds>86400 THEN RAISE EXCEPTION 'Checkpoint %: maximum event delay is 24 hours',i+1; END IF;
  IF kind<>'decision' AND coalesce(ev->>'assetId','')<>'' THEN
    SELECT a.payload,a.kind INTO asset,asset_kind FROM public.gm_studio_assets a WHERE a.id=(ev->>'assetId')::uuid AND a.owner_id=d.owner_id;
    IF NOT FOUND OR coalesce(asset->>'externalUrl','')='' THEN RAISE EXCEPTION 'Checkpoint %: use a public HTTPS media link, not a private uploaded asset',i+1; END IF;
    IF media_kind<>'link' AND asset_kind IS DISTINCT FROM media_kind THEN RAISE EXCEPTION 'Checkpoint %: asset type does not match event',i+1; END IF;
    media_source:=coalesce(nullif(asset->>'source',''),'url');
    IF media_kind='link' AND asset_kind IN ('audio','video','image') THEN media_kind:=asset_kind; END IF;
    media_url:=trim(asset->>'externalUrl');
  END IF;
  IF media_url<>'' AND (media_url !~ '^https://[^/@[:space:]]+([/?#]|$)' OR length(media_url)>2048) THEN RAISE EXCEPTION 'Checkpoint %: use a valid HTTPS media link',i+1; END IF;
  drive_file:=media_url ~ '^https://drive[.]google[.]com/file/d/[A-Za-z0-9_-]+(/(view|preview))?/?([?#].*)?$' OR (media_url ~ '^https://drive[.]google[.]com/(open|uc)/?[?]' AND media_url ~ '[?&]id=[A-Za-z0-9_-]+([&#]|$)');
  IF drive_file THEN media_source:='drive'; END IF;
  IF media_url<>'' AND NOT drive_file AND media_kind<>'link' AND (media_source='drive' OR media_url ~ '^https://(drive|docs)[.]google[.]com([/?#]|$)') THEN RAISE EXCEPTION 'Checkpoint %: use an individual Google Drive media file sharing link',i+1; END IF;
  IF media_url<>'' AND media_source='drive' AND NOT drive_file AND media_url !~ '^https://(drive|docs)[.]google[.]com([/?#]|$)' THEN RAISE EXCEPTION 'Checkpoint %: choose a Google Drive link or change media source',i+1; END IF;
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
    char_data:=jsonb_build_object('id',character_id,'name',sender,'role',left(coalesce(char_data->>'role',''),120),'avatar',portrait,'category',CASE WHEN char_data->>'category' IN ('suspect','witness','contact') THEN char_data->>'category' WHEN lower(coalesce(char_data->>'role','')) LIKE '%suspect%' THEN 'suspect' ELSE 'contact' END,'dossier',left(coalesce(char_data->>'publicDossier',''),3000),'alibi',left(coalesce(char_data->>'publicAlibi',''),1500));
  END IF;
  evs:=evs||jsonb_build_array(jsonb_build_object('type',kind,'trigger',trig,'sender',coalesce(nullif(sender,''),'Unknown'),'body',body,'url',media_url,'mediaKind',media_kind,'mediaSource',media_source,'character',char_data,'condition',condition_data,'decisionId',decision_key,'choices',choices,'delaySeconds',delay_seconds,'itemId',CASE WHEN kind IN ('evidence unlocked','image') AND coalesce(ev->>'itemId','') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12} IN ('evidence unlocked','image') THEN left(trim(coalesce(ev->>'itemTitle','')),120) ELSE NULL END,'itemKind',CASE WHEN kind IN ('evidence unlocked','image') THEN CASE WHEN ev->>'itemKind' IN ('clue','object','document','photograph','recording','key','artefact') THEN ev->>'itemKind' WHEN kind='image' THEN 'photograph' ELSE 'clue' END ELSE NULL END));
END LOOP;
IF EXISTS(SELECT 1 FROM jsonb_array_elements(evs) e WHERE e->>'itemId' IS NOT NULL GROUP BY e->>'itemId' HAVING count(*)>1) THEN RAISE EXCEPTION 'Duplicate inventory item at checkpoint %',i+1; END IF;
IF coalesce(p#>>'{puzzle,type}','text') NOT IN ('text','numeric lock','cipher','observation','visit','multiple choice') THEN RAISE EXCEPTION 'Unsupported puzzle type'; END IF;
IF coalesce(doc->'maps'->((p->>'floor')::integer)->>'mode','')<>'gps' THEN RAISE EXCEPTION 'Only outdoor maps are supported in this release'; END IF;
mode:=coalesce(p->>'activation','manual'); IF mode NOT IN ('manual','gps') OR coalesce(p->>'visibility','visible')<>'visible' THEN RAISE EXCEPTION 'Unsupported activation or hidden checkpoint'; END IF;
lat:=(p->>'lat')::double precision; lng:=(p->>'long')::double precision; rad:=coalesce((p->>'radius')::integer,30);
IF lat IS NULL OR lng IS NULL OR NOT(lat BETWEEN -90 AND 90 AND lng BETWEEN -180 AND 180 AND rad BETWEEN 5 AND 1000) THEN RAISE EXCEPTION 'Invalid coordinates or radius at checkpoint %',i+1; END IF;
IF has_players THEN
 SELECT * INTO oldp FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i;
 IF NOT FOUND OR oldp.checkpoint_id IS DISTINCT FROM (p->>'id')::uuid THEN RAISE EXCEPTION 'Players have started. Keep checkpoint order and identity unchanged (checkpoint %).',i+1; END IF;
 IF oldp.activation IS DISTINCT FROM mode OR (mode='gps' AND (oldp.latitude IS DISTINCT FROM lat OR oldp.longitude IS DISTINCT FROM lng OR oldp.radius IS DISTINCT FROM rad)) THEN RAISE EXCEPTION 'Players have started. GPS activation, coordinates and radius cannot change (checkpoint %).',i+1; END IF;
END IF;
IF visit_mode THEN answers_list:=ARRAY['visited'];
ELSE answers_list:=ARRAY(SELECT DISTINCT lower(trim(x)) FROM regexp_split_to_table(p#>>'{puzzle,answer}',E'\\r?\\n') x WHERE trim(x)<>''); END IF;
IF p#>>'{puzzle,type}'='multiple choice' THEN
 options_list:=ARRAY(SELECT trim(x) FROM regexp_split_to_table(coalesce(p#>>'{puzzle,options}',''),E'\\r?\\n') x WHERE trim(x)<>'');
 IF cardinality(options_list) NOT BETWEEN 2 AND 8 OR EXISTS(SELECT 1 FROM unnest(options_list) x WHERE length(x)>160) OR (SELECT count(DISTINCT lower(x)) FROM unnest(options_list) x)<>cardinality(options_list) THEN RAISE EXCEPTION 'Checkpoint %: provide 2 to 8 different answer options (max 160 characters)',i+1; END IF;
 IF EXISTS(SELECT 1 FROM unnest(answers_list) a WHERE NOT EXISTS(SELECT 1 FROM unnest(options_list) o WHERE lower(o)=a)) OR cardinality(answers_list)<>1 THEN RAISE EXCEPTION 'Checkpoint %: the correct answer must match exactly one option',i+1; END IF;
END IF;
IF cardinality(answers_list)=0 THEN RAISE EXCEPTION 'Checkpoint % needs an answer',i+1; END IF;
INSERT INTO ghost_private.puzzles(adventure_id,step,title,location,story,question,answers,hint,evidence,latitude,longitude,radius,activation,visibility,checkpoint_id,events,visit_only,answer_options)
VALUES(aid,i,p->>'name',coalesce(nullif(p->>'locationLabel',''),p->>'name'),coalesce(p->>'story',''),question_text,answers_list,coalesce(p#>>'{puzzle,hint}',''),coalesce(nullif(p->>'evidence',''),p->>'name'),lat,lng,rad,mode,'visible',(p->>'id')::uuid,evs,visit_mode,options_list)
ON CONFLICT(adventure_id,step) DO UPDATE SET title=excluded.title,location=excluded.location,story=excluded.story,question=excluded.question,answers=excluded.answers,hint=excluded.hint,evidence=excluded.evidence,latitude=excluded.latitude,longitude=excluded.longitude,radius=excluded.radius,activation=excluded.activation,visibility=excluded.visibility,checkpoint_id=excluded.checkpoint_id,events=excluded.events,visit_only=excluded.visit_only,answer_options=excluded.answer_options;
IF NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i AND q.events=evs) THEN RAISE EXCEPTION 'Checkpoint %: event snapshot verification failed. Changes rolled back.',i+1; END IF;
UPDATE ghost_private.puzzles SET ending_title=left(trim(coalesce(p->>'endingTitle','')),120),ending_text=left(trim(coalesce(p->>'endingText','')),5000) WHERE adventure_id=aid AND step=i;
event_total:=event_total+jsonb_array_length(evs);
i:=i+1;
END LOOP;
-- A route is a forward-only, fully reachable graph. Every branching node uses one
-- unconditional arrival/correct-answer decision with exactly one edge per option.
route_data:=NULL;
IF coalesce((doc#>>'{timeline,enabled}')::boolean,false) THEN
 IF doc#>>'{timeline,startId}' IS DISTINCT FROM doc#>>'{locations,0,id}' THEN RAISE EXCEPTION 'Branching routes must start at the first checkpoint'; END IF;
 IF jsonb_typeof(doc#>'{timeline,edges}') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid route connections'; END IF;
 route_data:='[]'::jsonb;
 FOR edge IN SELECT value FROM jsonb_array_elements(doc#>'{timeline,edges}') LOOP
  SELECT q.step INTO from_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.checkpoint_id::text=edge->>'from';
  SELECT q.step INTO to_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.checkpoint_id::text=edge->>'to';
  IF from_step IS NULL OR to_step IS NULL OR to_step<=from_step THEN RAISE EXCEPTION 'Route connections must lead to a later checkpoint'; END IF;
  IF edge->>'condition'='completed' THEN
   route_data:=route_data||jsonb_build_array(jsonb_build_object('from',from_step,'to',to_step,'decisionId',NULL,'choiceId',NULL));
  ELSIF edge->>'condition'='choice' THEN
   SELECT v.ev INTO route_decision FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(q.events) v(ev) WHERE q.adventure_id=aid AND q.step=from_step AND v.ev->>'type'='decision' AND v.ev->>'decisionId'=edge->>'decisionId' AND v.ev->>'trigger' IN ('arrival','correct answer') AND jsonb_typeof(v.ev->'condition') IS DISTINCT FROM 'object';
   IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(route_decision->'choices') o WHERE o->>'id'=edge->>'choiceId') THEN RAISE EXCEPTION 'Checkpoint %: choose an unconditional arrival or correct-answer decision and valid option at the source checkpoint',from_step+1; END IF;
   route_data:=route_data||jsonb_build_array(jsonb_build_object('from',from_step,'to',to_step,'decisionId',edge->>'decisionId','choiceId',edge->>'choiceId'));
  ELSE RAISE EXCEPTION 'Invalid route connection trigger'; END IF;
 END LOOP;
 FOR group_row IN SELECT (e->>'from')::integer AS source_step,count(*) AS edge_count,count(e->>'decisionId') AS choice_count,count(DISTINCT e->>'decisionId') AS decisions,count(DISTINCT e->>'choiceId') AS options,min(e->>'decisionId') AS decision_id FROM jsonb_array_elements(route_data) e GROUP BY 1 LOOP
  IF group_row.choice_count=0 THEN
   IF group_row.edge_count<>1 THEN RAISE EXCEPTION 'Checkpoint %: use one completion edge or a decision with one edge per option',group_row.source_step+1; END IF;
  ELSE
   IF group_row.choice_count<>group_row.edge_count OR group_row.decisions<>1 OR group_row.options<>group_row.edge_count THEN RAISE EXCEPTION 'Checkpoint %: use exactly one route per option from a single decision',group_row.source_step+1; END IF;
   SELECT v.ev INTO route_decision FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(q.events) v(ev) WHERE q.adventure_id=aid AND q.step=group_row.source_step AND v.ev->>'decisionId'=group_row.decision_id;
   IF group_row.edge_count<>jsonb_array_length(route_decision->'choices') THEN RAISE EXCEPTION 'Checkpoint %: every decision option needs a destination',group_row.source_step+1; END IF;
  END IF;
 END LOOP;
 WITH RECURSIVE reach(st) AS (SELECT 0 UNION SELECT (e->>'to')::integer FROM reach r CROSS JOIN LATERAL jsonb_array_elements(route_data) e WHERE (e->>'from')::integer=r.st) SELECT count(*) INTO reachable_count FROM reach;
 IF reachable_count<>i THEN RAISE EXCEPTION 'Every checkpoint must be reachable from the first checkpoint (connect missing locations or remove them)'; END IF;
 SELECT coalesce(jsonb_agg(e ORDER BY (e->>'from')::integer,(e->>'to')::integer,e->>'choiceId'),'[]'::jsonb) INTO route_data FROM jsonb_array_elements(route_data) e;
END IF;
IF has_players AND target.route_graph IS DISTINCT FROM route_data THEN RAISE EXCEPTION 'Teams have started. A physical route cannot be changed while their sessions exist. Use a new draft or the eligible test reset.'; END IF;
UPDATE ghost_private.adventures SET route_graph=route_data WHERE id=aid;
-- Preserve decisions already made by active teams. Test reset removes their sessions and choices together.
IF EXISTS(SELECT 1 FROM ghost_private.sessions sess JOIN ghost_private.codes c ON c.code=sess.code CROSS JOIN LATERAL jsonb_each(sess.story_choices) AS sc(decision_id,selected) WHERE c.adventure_id=aid AND NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(coalesce(q.events,'[]'::jsonb)) v CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(v->'choices')='array' THEN v->'choices' ELSE '[]'::jsonb END) o WHERE q.adventure_id=aid AND q.step=(sc.selected->>'step')::integer AND v->>'decisionId'=sc.decision_id AND v->>'type'='decision' AND o->>'id'=sc.selected->>'choiceId' AND o->>'label'=sc.selected->>'label' AND v->>'trigger'=sc.selected->>'trigger' AND coalesce(v->'condition','null'::jsonb)=coalesce(sc.selected->'condition','null'::jsonb))) THEN RAISE EXCEPTION 'A team has already made a decision. Keep its checkpoint, trigger, condition and selected choice unchanged, or use the test reset for an eligible test game.'; END IF;
SELECT coalesce(sum(CASE WHEN jsonb_typeof(q.events)='array' THEN jsonb_array_length(q.events) ELSE 0 END),0) INTO published_total FROM ghost_private.puzzles q WHERE q.adventure_id=aid;
IF published_total<>event_total THEN RAISE EXCEPTION 'Published event verification failed. Changes rolled back.'; END IF;
RETURN jsonb_build_object('id',aid,'version',d.version,'checkpoints',i,'event_count',published_total,'existing',false,'updated',target.id IS NOT NULL,'players_started',has_players,'branching',route_data IS NOT NULL);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.gm_play(p_action text,p_token uuid DEFAULT NULL,p_code text DEFAULT NULL,p_team text DEFAULT NULL,p_answer text DEFAULT NULL,p_step integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s ghost_private.sessions%rowtype; result jsonb; unlocked boolean; map_state jsonb; story_state jsonb; graph jsonb; done integer[]:='{}'::integer[]; checkpoint ghost_private.puzzles%rowtype; aid bigint; next_step integer; count_steps integer; route_message text:=''; branch_wrong boolean:=false; pending boolean:=false; branch_answer boolean:=false; server_now timestamptz; new_clock jsonb; next_story_at timestamptz; current_visit boolean; current_options text[]; game_title text; game_theme text; award_certificate boolean; max_points integer; inventory_state jsonb; final_step integer;
BEGIN
IF p_action IS NULL OR p_action NOT IN ('start','resume','hint','answer') THEN RAISE EXCEPTION 'Unknown action'; END IF;
IF p_action<>'start' THEN
SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
IF s.account_user_id IS NOT NULL AND s.account_user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Sign in to the account that saved this adventure'; END IF;
SELECT c.adventure_id,a.route_graph INTO aid,graph FROM ghost_private.codes c JOIN ghost_private.adventures a ON a.id=c.adventure_id WHERE c.code=s.code AND c.enabled;
IF NOT FOUND THEN RAISE EXCEPTION 'Access revoked'; END IF;
END IF;
IF p_action IN ('hint','answer') THEN
IF EXISTS(SELECT 1 FROM ghost_private.puzzles p JOIN ghost_private.codes c ON c.adventure_id=p.adventure_id WHERE c.code=s.code AND p.step=s.step AND p.activation='gps') AND NOT EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=s.token AND step=s.step) THEN RAISE EXCEPTION 'Discover the location first'; END IF;
END IF;
IF graph IS NOT NULL AND p_action='answer' THEN
 branch_answer:=true;
 IF p_step IS DISTINCT FROM s.step THEN RAISE EXCEPTION 'Checkpoint changed. Resume case.'; END IF;
 SELECT q.* INTO checkpoint FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=s.step;
 IF NOT FOUND THEN RAISE EXCEPTION 'Checkpoint unavailable'; END IF;
 IF s.step=ANY(s.route_completed) THEN route_message:='Checkpoint solved. Choose your next route.';
 ELSIF lower(trim(coalesce(p_answer,'')))=ANY(checkpoint.answers) THEN
  UPDATE ghost_private.sessions SET route_completed=array_append(route_completed,s.step),score=score+CASE WHEN hinted THEN 75 ELSE 100 END,hinted=false WHERE token=s.token RETURNING * INTO s;
 ELSE
  branch_wrong:=true;route_message:='Not quite. Try again or request a hint.';
 END IF;
END IF;
IF graph IS NOT NULL AND p_action='hint' AND s.step=ANY(s.route_completed) THEN RAISE EXCEPTION 'Checkpoint solved. Choose your next route.'; END IF;
-- Resolve a route only after the checkpoint is solved and its decision is recorded.
IF graph IS NOT NULL AND s.step=ANY(s.route_completed) THEN
 SELECT (e->>'to')::integer INTO next_step FROM jsonb_array_elements(graph) e WHERE (e->>'from')::integer=s.step AND (e->>'decisionId' IS NULL OR s.story_choices->(e->>'decisionId')->>'choiceId'=e->>'choiceId');
 IF NOT FOUND AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(graph) e WHERE (e->>'from')::integer=s.step) THEN SELECT count(*) INTO next_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid; END IF;
 IF next_step IS NOT NULL THEN UPDATE ghost_private.sessions SET step=next_step,hinted=false WHERE token=s.token RETURNING * INTO s; END IF;
END IF;
IF branch_answer THEN
 result:=public.gm_play_core_v083('resume',p_token,NULL,NULL,NULL,NULL);
 result:=result||jsonb_build_object('message',route_message);
ELSE
 result:=public.gm_play_core_v083(p_action,p_token,p_code,p_team,p_answer,p_step);
END IF;
-- Read the persisted route state after start/resume/answer. The core supplies only the current puzzle.
SELECT ss.* INTO s FROM ghost_private.sessions ss WHERE ss.token=(result->>'token')::uuid;
IF p_action='start' AND auth.uid() IS NOT NULL AND s.account_user_id IS NULL THEN UPDATE ghost_private.sessions SET account_user_id=auth.uid() WHERE token=s.token RETURNING * INTO s; END IF;
SELECT c.adventure_id,a.route_graph,a.title,a.visual_theme,a.certificate_enabled INTO aid,graph,game_title,game_theme,award_certificate FROM ghost_private.codes c JOIN ghost_private.adventures a ON a.id=c.adventure_id WHERE c.code=s.code;
done:=s.route_completed;
IF graph IS NOT NULL THEN
 pending:=s.step=ANY(done);
 result:=result||jsonb_build_object('journal',(SELECT coalesce(jsonb_agg(q.evidence ORDER BY q.step),'[]'::jsonb) FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=ANY(done)),
 'route',jsonb_build_object('enabled',true,'completed',cardinality(done),'awaitingChoice',pending));
 IF pending THEN result:=result||jsonb_build_object('message','Checkpoint solved. Choose your next route.'); END IF;
END IF;
-- Record the first wrong answer even if no event currently uses that trigger.
IF p_action='answer' AND ((graph IS NOT NULL AND branch_wrong) OR (graph IS NULL AND p_step=(result->>'step')::integer)) AND s.step<(result->>'total')::integer THEN
 INSERT INTO ghost_private.story_attempts(token,step) VALUES(s.token,s.step) ON CONFLICT DO NOTHING;
END IF;
-- Persist first qualifying trigger timestamps. Old sessions without a recorded time
-- are initialized once at their next observation; existing GPS timestamps are retained.
server_now:=clock_timestamp();
WITH visited AS (
 SELECT q.step,q.activation,(CASE WHEN graph IS NULL THEN q.step<s.step ELSE q.step=ANY(done) END) AS solved,
        di.token IS NOT NULL AS discovered,(to_jsonb(di)->>'discovered_at')::timestamptz AS discovered_at,
        EXISTS(SELECT 1 FROM ghost_private.story_attempts sa WHERE sa.token=s.token AND sa.step=q.step) AS attempted
 FROM ghost_private.puzzles q LEFT JOIN ghost_private.discoveries di ON di.token=s.token AND di.step=q.step
 WHERE q.adventure_id=aid AND (CASE WHEN graph IS NULL THEN q.step<=s.step ELSE q.step=ANY(done) OR q.step=s.step END)
), stamps AS (
 SELECT v.step::text||':arrival' AS k,coalesce(v.discovered_at,CASE WHEN v.step=0 AND v.activation IS DISTINCT FROM 'gps' THEN s.created_at ELSE server_now END,server_now) AS ts FROM visited v WHERE v.solved OR v.activation IS DISTINCT FROM 'gps' OR v.discovered
 UNION ALL SELECT v.step::text||':correct answer',server_now FROM visited v WHERE v.solved
 UNION ALL SELECT v.step::text||':incorrect answer',server_now FROM visited v WHERE v.attempted
 UNION ALL SELECT 'choice:'||c.key,coalesce((c.value->>'chosenAt')::timestamptz,server_now) FROM jsonb_each(s.story_choices) c
)
SELECT coalesce(jsonb_object_agg(st.k,st.ts),'{}'::jsonb) INTO new_clock FROM stamps st WHERE NOT(s.story_clock ? st.k);
IF new_clock<>'{}'::jsonb THEN UPDATE ghost_private.sessions SET story_clock=story_clock||new_clock WHERE token=s.token RETURNING * INTO s; END IF;
IF jsonb_typeof(result->'puzzle')='object' THEN
unlocked:=coalesce(result#>>'{puzzle,activation}','manual')<>'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=(result->>'token')::uuid AND step=(result->>'step')::integer);
result:=jsonb_set(result,'{puzzle,discovered}',to_jsonb(unlocked));
IF NOT unlocked THEN result:=jsonb_set(jsonb_set(result,'{puzzle,story}','""'::jsonb),'{puzzle,question}','""'::jsonb); END IF;
-- Only send option labels for the active, discovered puzzle; never its accepted answer.
SELECT q.visit_only,q.answer_options INTO current_visit,current_options FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=s.step;
result:=result #- '{puzzle,answer_options}';
result:=jsonb_set(result,'{puzzle,visitOnly}',to_jsonb(coalesce(current_visit,false)));
result:=jsonb_set(result,'{puzzle,answerOptions}',CASE WHEN unlocked AND current_options IS NOT NULL THEN to_jsonb(current_options) ELSE '[]'::jsonb END);
END IF;
-- Return only completed checkpoints and a GPS checkpoint discovered in this session.
SELECT jsonb_build_object(
 'enabled',coalesce(bool_or(q.activation='gps' AND q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND (CASE WHEN graph IS NULL THEN q.step <= (result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END)),false),
 'revealed',coalesce(jsonb_agg(jsonb_build_object('step',q.step,'title',q.title,'lat',q.latitude,'long',q.longitude,'radius',q.radius)
 ORDER BY q.step) FILTER (WHERE q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND
 ((CASE WHEN graph IS NULL THEN q.step < (result->>'step')::integer ELSE q.step=ANY(done) END) OR (q.step = (result->>'step')::integer AND d.token IS NOT NULL))), '[]'::jsonb),
 'remaining',CASE WHEN graph IS NULL THEN greatest(0,(result->>'total')::integer-(result->>'step')::integer-1) ELSE NULL END
) INTO map_state
FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
LEFT JOIN ghost_private.discoveries d ON d.token=sess.token AND d.step=q.step
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND (CASE WHEN graph IS NULL THEN q.step <= (result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END);
-- Derive the archive from server progress, discovery and first wrong attempts.
-- Never send event definitions belonging to locked or future checkpoints.
WITH eligible AS (
 SELECT jsonb_build_object('id',CASE WHEN v.ev->>'type'='decision' THEN 'decision:'||(v.ev->>'decisionId') ELSE q.step::text||':'||v.ord::text END,'step',q.step,'checkpoint',q.title,
 'type',v.ev->>'type','trigger',v.ev->>'trigger','sender',v.ev->>'sender','body',v.ev->>'body','url',v.ev->>'url','mediaKind',v.ev->>'mediaKind','character',v.ev->'character','itemId',v.ev->>'itemId','itemTitle',v.ev->>'itemTitle','itemKind',v.ev->>'itemKind') || CASE WHEN v.ev->>'type'='decision' THEN jsonb_build_object('decisionId',v.ev->>'decisionId','choices',v.ev->'choices','selectedChoice',sess.story_choices->(v.ev->>'decisionId')->>'choiceId','selectedLabel',sess.story_choices->(v.ev->>'decisionId')->>'label') ELSE '{}'::jsonb END AS event_payload,
  q.step AS checkpoint_step,CASE v.ev->>'trigger' WHEN 'arrival' THEN 0 WHEN 'incorrect answer' THEN 1 ELSE 2 END AS trigger_order,v.ord AS event_order,
  CASE WHEN v.ev->>'type'='decision' AND sess.story_choices->(v.ev->>'decisionId')->>'choiceId' IS NOT NULL THEN server_now
       ELSE greatest(coalesce((sess.story_clock->>(q.step::text||':'||(v.ev->>'trigger')))::timestamptz,server_now),
              coalesce((sess.story_clock->>('choice:'||(v.ev#>>'{condition,decisionId}')))::timestamptz,'-infinity'::timestamptz))
              + make_interval(secs=>coalesce((v.ev->>'delaySeconds')::integer,0)) END AS due_at
 FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.events)='array' THEN q.events ELSE '[]'::jsonb END) WITH ORDINALITY AS v(ev,ord)
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND (CASE WHEN graph IS NULL THEN q.step<=(result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END)
AND (jsonb_typeof(v.ev->'condition') IS DISTINCT FROM 'object' OR sess.story_choices->(v.ev#>>'{condition,decisionId}')->>'choiceId'=v.ev#>>'{condition,choiceId}')
AND (
 (v.ev->>'trigger'='arrival' AND ((CASE WHEN graph IS NULL THEN q.step<(result->>'step')::integer ELSE q.step=ANY(done) END) OR q.activation IS DISTINCT FROM 'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries di WHERE di.token=sess.token AND di.step=q.step)))
 OR (v.ev->>'trigger'='correct answer' AND (CASE WHEN graph IS NULL THEN q.step<(result->>'step')::integer ELSE q.step=ANY(done) END))
 OR (v.ev->>'trigger'='incorrect answer' AND EXISTS(SELECT 1 FROM ghost_private.story_attempts sa WHERE sa.token=sess.token AND sa.step=q.step))
)
)
SELECT coalesce(jsonb_agg(e.event_payload ORDER BY e.checkpoint_step,e.trigger_order,e.event_order) FILTER (WHERE e.due_at<=server_now),'[]'::jsonb),
 min(e.due_at) FILTER (WHERE e.due_at>server_now)
 INTO story_state,next_story_at FROM eligible e;
-- Only solved journal entries and already delivered evidence events can enter the inventory.
SELECT coalesce(jsonb_agg(jsonb_build_object('id','journal:'||q.step,'title',q.title,'kind','clue','body',q.evidence,'checkpoint',q.title) ORDER BY q.step),'[]'::jsonb)
INTO inventory_state FROM ghost_private.puzzles q
WHERE q.adventure_id=aid AND (CASE WHEN graph IS NULL THEN q.step<s.step ELSE q.step=ANY(done) END) AND trim(coalesce(q.evidence,''))<>'';
inventory_state:=inventory_state||(SELECT coalesce(jsonb_agg(jsonb_build_object('id','event:'||CASE WHEN e->>'itemId' IS NOT NULL THEN (e->>'step')||':'||(e->>'itemId') ELSE e->>'id' END,'title',coalesce(nullif(e->>'itemTitle',''),nullif(e->>'sender',''),'Evidence'),'kind',coalesce(nullif(e->>'itemKind',''),CASE WHEN e->>'type'='image' THEN 'photograph' ELSE 'clue' END),'body',e->>'body','url',e->>'url','mediaKind',e->>'mediaKind','checkpoint',e->>'checkpoint','eventId',e->>'id')),'[]'::jsonb) FROM jsonb_array_elements(story_state) e WHERE e->>'type' IN ('evidence unlocked','image'));
IF s.step>=(result->>'total')::integer AND (result->>'total')::integer>0 AND s.ending_snapshot IS NULL THEN
 final_step:=CASE WHEN graph IS NULL THEN (result->>'total')::integer-1 ELSE done[cardinality(done)] END;
 SELECT q.* INTO checkpoint FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=final_step;
 IF FOUND THEN UPDATE ghost_private.sessions SET ending_snapshot=jsonb_build_object('title',coalesce(nullif(checkpoint.ending_title,''),'Adventure complete'),'body',checkpoint.ending_text,'checkpoint',checkpoint.title) WHERE token=s.token RETURNING * INTO s; END IF;
END IF;
-- Issue one durable, non-accredited completion certificate per completed session.
IF s.step>=(result->>'total')::integer AND (result->>'total')::integer>0 AND award_certificate AND s.certificate_snapshot IS NULL THEN
 max_points:=100*(CASE WHEN graph IS NULL THEN (result->>'total')::integer ELSE cardinality(s.route_completed) END);
 UPDATE ghost_private.sessions SET certificate_snapshot=jsonb_build_object('code','CMH-'||upper(replace(gen_random_uuid()::text,'-','')),'team',s.team,'adventure',game_title,'issuedAt',clock_timestamp(),'score',s.score,'maxScore',max_points,'theme',game_theme) WHERE token=s.token RETURNING * INTO s;
END IF;
RETURN (((((result #- '{puzzle,events}') #- '{adventure,route_graph}') #- '{puzzle,ending_title}') #- '{puzzle,ending_text}') - ARRAY['story_choices','story_clock','route_completed','route_graph','account_user_id','certificate_snapshot','case_board','ending_snapshot']) || jsonb_build_object('visualTheme',coalesce(game_theme,'classic'),'accountSaved',s.account_user_id IS NOT NULL,'certificate',s.certificate_snapshot,'inventory',inventory_state,'caseBoard',s.case_board,'ending',s.ending_snapshot,'fog',map_state,'storyEvents',story_state,'storyNextMs',CASE WHEN next_story_at IS NULL THEN NULL ELSE greatest(0,ceil(extract(epoch FROM (next_story_at-clock_timestamp()))*1000))::bigint END);
END $$;
REVOKE ALL ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.gm_case_board(p_token uuid,p_kind text,p_id text,p_note text DEFAULT '',p_link text DEFAULT '',p_status text DEFAULT 'unreviewed')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE g jsonb; b jsonb; entry jsonb; path text[]; c jsonb;
BEGIN
-- gm_play enforces code validity, account ownership and session lock.
g:=public.gm_play('resume',p_token,NULL,NULL,NULL,NULL);
IF p_id IS NULL OR length(p_id)>200 OR length(coalesce(p_note,''))>2000 OR length(coalesce(p_link,''))>200 THEN RAISE EXCEPTION 'Invalid case board entry'; END IF;
IF p_kind='item' THEN
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'inventory') e WHERE e->>'id'=p_id) THEN RAISE EXCEPTION 'Evidence has not been unlocked'; END IF;
 IF coalesce(p_link,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'storyEvents') e WHERE e#>>'{character,id}'=p_link) THEN RAISE EXCEPTION 'Contact has not been unlocked'; END IF;
 path:=ARRAY['items',p_id];entry:=jsonb_build_object('note',coalesce(p_note,''),'link',coalesce(p_link,''));
ELSIF p_kind='contact' THEN
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'storyEvents') e WHERE e#>>'{character,id}'=p_id) THEN RAISE EXCEPTION 'Contact has not been unlocked'; END IF;
 IF p_status IS NULL OR p_status NOT IN ('unreviewed','person of interest','cleared') THEN RAISE EXCEPTION 'Invalid review status'; END IF;
 path:=ARRAY['contacts',p_id];entry:=jsonb_build_object('note',coalesce(p_note,''),'status',p_status);
ELSE RAISE EXCEPTION 'Unknown case board action'; END IF;
SELECT case_board INTO b FROM ghost_private.sessions WHERE token=p_token;
b:=jsonb_set(b,path,entry,true);
IF octet_length(b::text)>262144 THEN RAISE EXCEPTION 'Case board is full; shorten or remove notes'; END IF;
UPDATE ghost_private.sessions SET case_board=b WHERE token=p_token;
RETURN b;
END $$;
REVOKE ALL ON FUNCTION public.gm_case_board(uuid,text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_case_board(uuid,text,text,text,text,text) TO anon,authenticated;
COMMIT;
 THEN ev->>'itemId' ELSE NULL END,'itemTitle',CASE WHEN kind IN ('evidence unlocked','image') THEN left(trim(coalesce(ev->>'itemTitle','')),120) ELSE NULL END,'itemKind',CASE WHEN kind IN ('evidence unlocked','image') THEN CASE WHEN ev->>'itemKind' IN ('clue','object','document','photograph','recording','key','artefact') THEN ev->>'itemKind' WHEN kind='image' THEN 'photograph' ELSE 'clue' END ELSE NULL END));
END LOOP;
IF coalesce(p#>>'{puzzle,type}','text') NOT IN ('text','numeric lock','cipher','observation','visit','multiple choice') THEN RAISE EXCEPTION 'Unsupported puzzle type'; END IF;
IF coalesce(doc->'maps'->((p->>'floor')::integer)->>'mode','')<>'gps' THEN RAISE EXCEPTION 'Only outdoor maps are supported in this release'; END IF;
mode:=coalesce(p->>'activation','manual'); IF mode NOT IN ('manual','gps') OR coalesce(p->>'visibility','visible')<>'visible' THEN RAISE EXCEPTION 'Unsupported activation or hidden checkpoint'; END IF;
lat:=(p->>'lat')::double precision; lng:=(p->>'long')::double precision; rad:=coalesce((p->>'radius')::integer,30);
IF lat IS NULL OR lng IS NULL OR NOT(lat BETWEEN -90 AND 90 AND lng BETWEEN -180 AND 180 AND rad BETWEEN 5 AND 1000) THEN RAISE EXCEPTION 'Invalid coordinates or radius at checkpoint %',i+1; END IF;
IF has_players THEN
 SELECT * INTO oldp FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i;
 IF NOT FOUND OR oldp.checkpoint_id IS DISTINCT FROM (p->>'id')::uuid THEN RAISE EXCEPTION 'Players have started. Keep checkpoint order and identity unchanged (checkpoint %).',i+1; END IF;
 IF oldp.activation IS DISTINCT FROM mode OR (mode='gps' AND (oldp.latitude IS DISTINCT FROM lat OR oldp.longitude IS DISTINCT FROM lng OR oldp.radius IS DISTINCT FROM rad)) THEN RAISE EXCEPTION 'Players have started. GPS activation, coordinates and radius cannot change (checkpoint %).',i+1; END IF;
END IF;
IF visit_mode THEN answers_list:=ARRAY['visited'];
ELSE answers_list:=ARRAY(SELECT DISTINCT lower(trim(x)) FROM regexp_split_to_table(p#>>'{puzzle,answer}',E'\\r?\\n') x WHERE trim(x)<>''); END IF;
IF p#>>'{puzzle,type}'='multiple choice' THEN
 options_list:=ARRAY(SELECT trim(x) FROM regexp_split_to_table(coalesce(p#>>'{puzzle,options}',''),E'\\r?\\n') x WHERE trim(x)<>'');
 IF cardinality(options_list) NOT BETWEEN 2 AND 8 OR EXISTS(SELECT 1 FROM unnest(options_list) x WHERE length(x)>160) OR (SELECT count(DISTINCT lower(x)) FROM unnest(options_list) x)<>cardinality(options_list) THEN RAISE EXCEPTION 'Checkpoint %: provide 2 to 8 different answer options (max 160 characters)',i+1; END IF;
 IF EXISTS(SELECT 1 FROM unnest(answers_list) a WHERE NOT EXISTS(SELECT 1 FROM unnest(options_list) o WHERE lower(o)=a)) OR cardinality(answers_list)<>1 THEN RAISE EXCEPTION 'Checkpoint %: the correct answer must match exactly one option',i+1; END IF;
END IF;
IF cardinality(answers_list)=0 THEN RAISE EXCEPTION 'Checkpoint % needs an answer',i+1; END IF;
INSERT INTO ghost_private.puzzles(adventure_id,step,title,location,story,question,answers,hint,evidence,latitude,longitude,radius,activation,visibility,checkpoint_id,events,visit_only,answer_options)
VALUES(aid,i,p->>'name',coalesce(nullif(p->>'locationLabel',''),p->>'name'),coalesce(p->>'story',''),question_text,answers_list,coalesce(p#>>'{puzzle,hint}',''),coalesce(nullif(p->>'evidence',''),p->>'name'),lat,lng,rad,mode,'visible',(p->>'id')::uuid,evs,visit_mode,options_list)
ON CONFLICT(adventure_id,step) DO UPDATE SET title=excluded.title,location=excluded.location,story=excluded.story,question=excluded.question,answers=excluded.answers,hint=excluded.hint,evidence=excluded.evidence,latitude=excluded.latitude,longitude=excluded.longitude,radius=excluded.radius,activation=excluded.activation,visibility=excluded.visibility,checkpoint_id=excluded.checkpoint_id,events=excluded.events,visit_only=excluded.visit_only,answer_options=excluded.answer_options;
IF NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=i AND q.events=evs) THEN RAISE EXCEPTION 'Checkpoint %: event snapshot verification failed. Changes rolled back.',i+1; END IF;
UPDATE ghost_private.puzzles SET ending_title=left(trim(coalesce(p->>'endingTitle','')),120),ending_text=left(trim(coalesce(p->>'endingText','')),5000) WHERE adventure_id=aid AND step=i;
event_total:=event_total+jsonb_array_length(evs);
i:=i+1;
END LOOP;
-- A route is a forward-only, fully reachable graph. Every branching node uses one
-- unconditional arrival/correct-answer decision with exactly one edge per option.
route_data:=NULL;
IF coalesce((doc#>>'{timeline,enabled}')::boolean,false) THEN
 IF doc#>>'{timeline,startId}' IS DISTINCT FROM doc#>>'{locations,0,id}' THEN RAISE EXCEPTION 'Branching routes must start at the first checkpoint'; END IF;
 IF jsonb_typeof(doc#>'{timeline,edges}') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid route connections'; END IF;
 route_data:='[]'::jsonb;
 FOR edge IN SELECT value FROM jsonb_array_elements(doc#>'{timeline,edges}') LOOP
  SELECT q.step INTO from_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.checkpoint_id::text=edge->>'from';
  SELECT q.step INTO to_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.checkpoint_id::text=edge->>'to';
  IF from_step IS NULL OR to_step IS NULL OR to_step<=from_step THEN RAISE EXCEPTION 'Route connections must lead to a later checkpoint'; END IF;
  IF edge->>'condition'='completed' THEN
   route_data:=route_data||jsonb_build_array(jsonb_build_object('from',from_step,'to',to_step,'decisionId',NULL,'choiceId',NULL));
  ELSIF edge->>'condition'='choice' THEN
   SELECT v.ev INTO route_decision FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(q.events) v(ev) WHERE q.adventure_id=aid AND q.step=from_step AND v.ev->>'type'='decision' AND v.ev->>'decisionId'=edge->>'decisionId' AND v.ev->>'trigger' IN ('arrival','correct answer') AND jsonb_typeof(v.ev->'condition') IS DISTINCT FROM 'object';
   IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(route_decision->'choices') o WHERE o->>'id'=edge->>'choiceId') THEN RAISE EXCEPTION 'Checkpoint %: choose an unconditional arrival or correct-answer decision and valid option at the source checkpoint',from_step+1; END IF;
   route_data:=route_data||jsonb_build_array(jsonb_build_object('from',from_step,'to',to_step,'decisionId',edge->>'decisionId','choiceId',edge->>'choiceId'));
  ELSE RAISE EXCEPTION 'Invalid route connection trigger'; END IF;
 END LOOP;
 FOR group_row IN SELECT (e->>'from')::integer AS source_step,count(*) AS edge_count,count(e->>'decisionId') AS choice_count,count(DISTINCT e->>'decisionId') AS decisions,count(DISTINCT e->>'choiceId') AS options,min(e->>'decisionId') AS decision_id FROM jsonb_array_elements(route_data) e GROUP BY 1 LOOP
  IF group_row.choice_count=0 THEN
   IF group_row.edge_count<>1 THEN RAISE EXCEPTION 'Checkpoint %: use one completion edge or a decision with one edge per option',group_row.source_step+1; END IF;
  ELSE
   IF group_row.choice_count<>group_row.edge_count OR group_row.decisions<>1 OR group_row.options<>group_row.edge_count THEN RAISE EXCEPTION 'Checkpoint %: use exactly one route per option from a single decision',group_row.source_step+1; END IF;
   SELECT v.ev INTO route_decision FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(q.events) v(ev) WHERE q.adventure_id=aid AND q.step=group_row.source_step AND v.ev->>'decisionId'=group_row.decision_id;
   IF group_row.edge_count<>jsonb_array_length(route_decision->'choices') THEN RAISE EXCEPTION 'Checkpoint %: every decision option needs a destination',group_row.source_step+1; END IF;
  END IF;
 END LOOP;
 WITH RECURSIVE reach(st) AS (SELECT 0 UNION SELECT (e->>'to')::integer FROM reach r CROSS JOIN LATERAL jsonb_array_elements(route_data) e WHERE (e->>'from')::integer=r.st) SELECT count(*) INTO reachable_count FROM reach;
 IF reachable_count<>i THEN RAISE EXCEPTION 'Every checkpoint must be reachable from the first checkpoint (connect missing locations or remove them)'; END IF;
 SELECT coalesce(jsonb_agg(e ORDER BY (e->>'from')::integer,(e->>'to')::integer,e->>'choiceId'),'[]'::jsonb) INTO route_data FROM jsonb_array_elements(route_data) e;
END IF;
IF has_players AND target.route_graph IS DISTINCT FROM route_data THEN RAISE EXCEPTION 'Teams have started. A physical route cannot be changed while their sessions exist. Use a new draft or the eligible test reset.'; END IF;
UPDATE ghost_private.adventures SET route_graph=route_data WHERE id=aid;
-- Preserve decisions already made by active teams. Test reset removes their sessions and choices together.
IF EXISTS(SELECT 1 FROM ghost_private.sessions sess JOIN ghost_private.codes c ON c.code=sess.code CROSS JOIN LATERAL jsonb_each(sess.story_choices) AS sc(decision_id,selected) WHERE c.adventure_id=aid AND NOT EXISTS(SELECT 1 FROM ghost_private.puzzles q CROSS JOIN LATERAL jsonb_array_elements(coalesce(q.events,'[]'::jsonb)) v CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(v->'choices')='array' THEN v->'choices' ELSE '[]'::jsonb END) o WHERE q.adventure_id=aid AND q.step=(sc.selected->>'step')::integer AND v->>'decisionId'=sc.decision_id AND v->>'type'='decision' AND o->>'id'=sc.selected->>'choiceId' AND o->>'label'=sc.selected->>'label' AND v->>'trigger'=sc.selected->>'trigger' AND coalesce(v->'condition','null'::jsonb)=coalesce(sc.selected->'condition','null'::jsonb))) THEN RAISE EXCEPTION 'A team has already made a decision. Keep its checkpoint, trigger, condition and selected choice unchanged, or use the test reset for an eligible test game.'; END IF;
SELECT coalesce(sum(CASE WHEN jsonb_typeof(q.events)='array' THEN jsonb_array_length(q.events) ELSE 0 END),0) INTO published_total FROM ghost_private.puzzles q WHERE q.adventure_id=aid;
IF published_total<>event_total THEN RAISE EXCEPTION 'Published event verification failed. Changes rolled back.'; END IF;
RETURN jsonb_build_object('id',aid,'version',d.version,'checkpoints',i,'event_count',published_total,'existing',false,'updated',target.id IS NOT NULL,'players_started',has_players,'branching',route_data IS NOT NULL);
END $$;
REVOKE ALL ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_publish_to(uuid,integer,bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.gm_play(p_action text,p_token uuid DEFAULT NULL,p_code text DEFAULT NULL,p_team text DEFAULT NULL,p_answer text DEFAULT NULL,p_step integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s ghost_private.sessions%rowtype; result jsonb; unlocked boolean; map_state jsonb; story_state jsonb; graph jsonb; done integer[]:='{}'::integer[]; checkpoint ghost_private.puzzles%rowtype; aid bigint; next_step integer; count_steps integer; route_message text:=''; branch_wrong boolean:=false; pending boolean:=false; branch_answer boolean:=false; server_now timestamptz; new_clock jsonb; next_story_at timestamptz; current_visit boolean; current_options text[]; game_title text; game_theme text; award_certificate boolean; max_points integer; inventory_state jsonb; final_step integer;
BEGIN
IF p_action IS NULL OR p_action NOT IN ('start','resume','hint','answer') THEN RAISE EXCEPTION 'Unknown action'; END IF;
IF p_action<>'start' THEN
SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
IF s.account_user_id IS NOT NULL AND s.account_user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Sign in to the account that saved this adventure'; END IF;
SELECT c.adventure_id,a.route_graph INTO aid,graph FROM ghost_private.codes c JOIN ghost_private.adventures a ON a.id=c.adventure_id WHERE c.code=s.code AND c.enabled;
IF NOT FOUND THEN RAISE EXCEPTION 'Access revoked'; END IF;
END IF;
IF p_action IN ('hint','answer') THEN
IF EXISTS(SELECT 1 FROM ghost_private.puzzles p JOIN ghost_private.codes c ON c.adventure_id=p.adventure_id WHERE c.code=s.code AND p.step=s.step AND p.activation='gps') AND NOT EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=s.token AND step=s.step) THEN RAISE EXCEPTION 'Discover the location first'; END IF;
END IF;
IF graph IS NOT NULL AND p_action='answer' THEN
 branch_answer:=true;
 IF p_step IS DISTINCT FROM s.step THEN RAISE EXCEPTION 'Checkpoint changed. Resume case.'; END IF;
 SELECT q.* INTO checkpoint FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=s.step;
 IF NOT FOUND THEN RAISE EXCEPTION 'Checkpoint unavailable'; END IF;
 IF s.step=ANY(s.route_completed) THEN route_message:='Checkpoint solved. Choose your next route.';
 ELSIF lower(trim(coalesce(p_answer,'')))=ANY(checkpoint.answers) THEN
  UPDATE ghost_private.sessions SET route_completed=array_append(route_completed,s.step),score=score+CASE WHEN hinted THEN 75 ELSE 100 END,hinted=false WHERE token=s.token RETURNING * INTO s;
 ELSE
  branch_wrong:=true;route_message:='Not quite. Try again or request a hint.';
 END IF;
END IF;
IF graph IS NOT NULL AND p_action='hint' AND s.step=ANY(s.route_completed) THEN RAISE EXCEPTION 'Checkpoint solved. Choose your next route.'; END IF;
-- Resolve a route only after the checkpoint is solved and its decision is recorded.
IF graph IS NOT NULL AND s.step=ANY(s.route_completed) THEN
 SELECT (e->>'to')::integer INTO next_step FROM jsonb_array_elements(graph) e WHERE (e->>'from')::integer=s.step AND (e->>'decisionId' IS NULL OR s.story_choices->(e->>'decisionId')->>'choiceId'=e->>'choiceId');
 IF NOT FOUND AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(graph) e WHERE (e->>'from')::integer=s.step) THEN SELECT count(*) INTO next_step FROM ghost_private.puzzles q WHERE q.adventure_id=aid; END IF;
 IF next_step IS NOT NULL THEN UPDATE ghost_private.sessions SET step=next_step,hinted=false WHERE token=s.token RETURNING * INTO s; END IF;
END IF;
IF branch_answer THEN
 result:=public.gm_play_core_v083('resume',p_token,NULL,NULL,NULL,NULL);
 result:=result||jsonb_build_object('message',route_message);
ELSE
 result:=public.gm_play_core_v083(p_action,p_token,p_code,p_team,p_answer,p_step);
END IF;
-- Read the persisted route state after start/resume/answer. The core supplies only the current puzzle.
SELECT ss.* INTO s FROM ghost_private.sessions ss WHERE ss.token=(result->>'token')::uuid;
IF p_action='start' AND auth.uid() IS NOT NULL AND s.account_user_id IS NULL THEN UPDATE ghost_private.sessions SET account_user_id=auth.uid() WHERE token=s.token RETURNING * INTO s; END IF;
SELECT c.adventure_id,a.route_graph,a.title,a.visual_theme,a.certificate_enabled INTO aid,graph,game_title,game_theme,award_certificate FROM ghost_private.codes c JOIN ghost_private.adventures a ON a.id=c.adventure_id WHERE c.code=s.code;
done:=s.route_completed;
IF graph IS NOT NULL THEN
 pending:=s.step=ANY(done);
 result:=result||jsonb_build_object('journal',(SELECT coalesce(jsonb_agg(q.evidence ORDER BY q.step),'[]'::jsonb) FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=ANY(done)),
 'route',jsonb_build_object('enabled',true,'completed',cardinality(done),'awaitingChoice',pending));
 IF pending THEN result:=result||jsonb_build_object('message','Checkpoint solved. Choose your next route.'); END IF;
END IF;
-- Record the first wrong answer even if no event currently uses that trigger.
IF p_action='answer' AND ((graph IS NOT NULL AND branch_wrong) OR (graph IS NULL AND p_step=(result->>'step')::integer)) AND s.step<(result->>'total')::integer THEN
 INSERT INTO ghost_private.story_attempts(token,step) VALUES(s.token,s.step) ON CONFLICT DO NOTHING;
END IF;
-- Persist first qualifying trigger timestamps. Old sessions without a recorded time
-- are initialized once at their next observation; existing GPS timestamps are retained.
server_now:=clock_timestamp();
WITH visited AS (
 SELECT q.step,q.activation,(CASE WHEN graph IS NULL THEN q.step<s.step ELSE q.step=ANY(done) END) AS solved,
        di.token IS NOT NULL AS discovered,(to_jsonb(di)->>'discovered_at')::timestamptz AS discovered_at,
        EXISTS(SELECT 1 FROM ghost_private.story_attempts sa WHERE sa.token=s.token AND sa.step=q.step) AS attempted
 FROM ghost_private.puzzles q LEFT JOIN ghost_private.discoveries di ON di.token=s.token AND di.step=q.step
 WHERE q.adventure_id=aid AND (CASE WHEN graph IS NULL THEN q.step<=s.step ELSE q.step=ANY(done) OR q.step=s.step END)
), stamps AS (
 SELECT v.step::text||':arrival' AS k,coalesce(v.discovered_at,CASE WHEN v.step=0 AND v.activation IS DISTINCT FROM 'gps' THEN s.created_at ELSE server_now END,server_now) AS ts FROM visited v WHERE v.solved OR v.activation IS DISTINCT FROM 'gps' OR v.discovered
 UNION ALL SELECT v.step::text||':correct answer',server_now FROM visited v WHERE v.solved
 UNION ALL SELECT v.step::text||':incorrect answer',server_now FROM visited v WHERE v.attempted
 UNION ALL SELECT 'choice:'||c.key,coalesce((c.value->>'chosenAt')::timestamptz,server_now) FROM jsonb_each(s.story_choices) c
)
SELECT coalesce(jsonb_object_agg(st.k,st.ts),'{}'::jsonb) INTO new_clock FROM stamps st WHERE NOT(s.story_clock ? st.k);
IF new_clock<>'{}'::jsonb THEN UPDATE ghost_private.sessions SET story_clock=story_clock||new_clock WHERE token=s.token RETURNING * INTO s; END IF;
IF jsonb_typeof(result->'puzzle')='object' THEN
unlocked:=coalesce(result#>>'{puzzle,activation}','manual')<>'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=(result->>'token')::uuid AND step=(result->>'step')::integer);
result:=jsonb_set(result,'{puzzle,discovered}',to_jsonb(unlocked));
IF NOT unlocked THEN result:=jsonb_set(jsonb_set(result,'{puzzle,story}','""'::jsonb),'{puzzle,question}','""'::jsonb); END IF;
-- Only send option labels for the active, discovered puzzle; never its accepted answer.
SELECT q.visit_only,q.answer_options INTO current_visit,current_options FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=s.step;
result:=result #- '{puzzle,answer_options}';
result:=jsonb_set(result,'{puzzle,visitOnly}',to_jsonb(coalesce(current_visit,false)));
result:=jsonb_set(result,'{puzzle,answerOptions}',CASE WHEN unlocked AND current_options IS NOT NULL THEN to_jsonb(current_options) ELSE '[]'::jsonb END);
END IF;
-- Return only completed checkpoints and a GPS checkpoint discovered in this session.
SELECT jsonb_build_object(
 'enabled',coalesce(bool_or(q.activation='gps' AND q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND (CASE WHEN graph IS NULL THEN q.step <= (result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END)),false),
 'revealed',coalesce(jsonb_agg(jsonb_build_object('step',q.step,'title',q.title,'lat',q.latitude,'long',q.longitude,'radius',q.radius)
 ORDER BY q.step) FILTER (WHERE q.latitude IS NOT NULL AND q.longitude IS NOT NULL AND
 ((CASE WHEN graph IS NULL THEN q.step < (result->>'step')::integer ELSE q.step=ANY(done) END) OR (q.step = (result->>'step')::integer AND d.token IS NOT NULL))), '[]'::jsonb),
 'remaining',CASE WHEN graph IS NULL THEN greatest(0,(result->>'total')::integer-(result->>'step')::integer-1) ELSE NULL END
) INTO map_state
FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
LEFT JOIN ghost_private.discoveries d ON d.token=sess.token AND d.step=q.step
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND (CASE WHEN graph IS NULL THEN q.step <= (result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END);
-- Derive the archive from server progress, discovery and first wrong attempts.
-- Never send event definitions belonging to locked or future checkpoints.
WITH eligible AS (
 SELECT jsonb_build_object('id',CASE WHEN v.ev->>'type'='decision' THEN 'decision:'||(v.ev->>'decisionId') ELSE q.step::text||':'||v.ord::text END,'step',q.step,'checkpoint',q.title,
 'type',v.ev->>'type','trigger',v.ev->>'trigger','sender',v.ev->>'sender','body',v.ev->>'body','url',v.ev->>'url','mediaKind',v.ev->>'mediaKind','character',v.ev->'character','itemTitle',v.ev->>'itemTitle','itemKind',v.ev->>'itemKind') || CASE WHEN v.ev->>'type'='decision' THEN jsonb_build_object('decisionId',v.ev->>'decisionId','choices',v.ev->'choices','selectedChoice',sess.story_choices->(v.ev->>'decisionId')->>'choiceId','selectedLabel',sess.story_choices->(v.ev->>'decisionId')->>'label') ELSE '{}'::jsonb END AS event_payload,
  q.step AS checkpoint_step,CASE v.ev->>'trigger' WHEN 'arrival' THEN 0 WHEN 'incorrect answer' THEN 1 ELSE 2 END AS trigger_order,v.ord AS event_order,
  CASE WHEN v.ev->>'type'='decision' AND sess.story_choices->(v.ev->>'decisionId')->>'choiceId' IS NOT NULL THEN server_now
       ELSE greatest(coalesce((sess.story_clock->>(q.step::text||':'||(v.ev->>'trigger')))::timestamptz,server_now),
              coalesce((sess.story_clock->>('choice:'||(v.ev#>>'{condition,decisionId}')))::timestamptz,'-infinity'::timestamptz))
              + make_interval(secs=>coalesce((v.ev->>'delaySeconds')::integer,0)) END AS due_at
 FROM ghost_private.sessions sess
JOIN ghost_private.codes c ON c.code=sess.code
JOIN ghost_private.puzzles q ON q.adventure_id=c.adventure_id
CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.events)='array' THEN q.events ELSE '[]'::jsonb END) WITH ORDINALITY AS v(ev,ord)
WHERE sess.token=(result->>'token')::uuid AND c.enabled AND (CASE WHEN graph IS NULL THEN q.step<=(result->>'step')::integer ELSE q.step=ANY(done) OR q.step=s.step END)
AND (jsonb_typeof(v.ev->'condition') IS DISTINCT FROM 'object' OR sess.story_choices->(v.ev#>>'{condition,decisionId}')->>'choiceId'=v.ev#>>'{condition,choiceId}')
AND (
 (v.ev->>'trigger'='arrival' AND ((CASE WHEN graph IS NULL THEN q.step<(result->>'step')::integer ELSE q.step=ANY(done) END) OR q.activation IS DISTINCT FROM 'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries di WHERE di.token=sess.token AND di.step=q.step)))
 OR (v.ev->>'trigger'='correct answer' AND (CASE WHEN graph IS NULL THEN q.step<(result->>'step')::integer ELSE q.step=ANY(done) END))
 OR (v.ev->>'trigger'='incorrect answer' AND EXISTS(SELECT 1 FROM ghost_private.story_attempts sa WHERE sa.token=sess.token AND sa.step=q.step))
)
)
SELECT coalesce(jsonb_agg(e.event_payload ORDER BY e.checkpoint_step,e.trigger_order,e.event_order) FILTER (WHERE e.due_at<=server_now),'[]'::jsonb),
 min(e.due_at) FILTER (WHERE e.due_at>server_now)
 INTO story_state,next_story_at FROM eligible e;
-- Only solved journal entries and already delivered evidence events can enter the inventory.
SELECT coalesce(jsonb_agg(jsonb_build_object('id','journal:'||q.step,'title',q.title,'kind','clue','body',q.evidence,'checkpoint',q.title) ORDER BY q.step),'[]'::jsonb)
INTO inventory_state FROM ghost_private.puzzles q
WHERE q.adventure_id=aid AND (CASE WHEN graph IS NULL THEN q.step<s.step ELSE q.step=ANY(done) END) AND trim(coalesce(q.evidence,''))<>'';
inventory_state:=inventory_state||(SELECT coalesce(jsonb_agg(jsonb_build_object('id','event:'||(e->>'id'),'title',coalesce(nullif(e->>'itemTitle',''),nullif(e->>'sender',''),'Evidence'),'kind',coalesce(nullif(e->>'itemKind',''),CASE WHEN e->>'type'='image' THEN 'photograph' ELSE 'clue' END),'body',e->>'body','url',e->>'url','mediaKind',e->>'mediaKind','checkpoint',e->>'checkpoint','eventId',e->>'id')),'[]'::jsonb) FROM jsonb_array_elements(story_state) e WHERE e->>'type' IN ('evidence unlocked','image'));
IF s.step>=(result->>'total')::integer AND (result->>'total')::integer>0 AND s.ending_snapshot IS NULL THEN
 final_step:=CASE WHEN graph IS NULL THEN (result->>'total')::integer-1 ELSE done[cardinality(done)] END;
 SELECT q.* INTO checkpoint FROM ghost_private.puzzles q WHERE q.adventure_id=aid AND q.step=final_step;
 IF FOUND THEN UPDATE ghost_private.sessions SET ending_snapshot=jsonb_build_object('title',coalesce(nullif(checkpoint.ending_title,''),'Adventure complete'),'body',checkpoint.ending_text,'checkpoint',checkpoint.title) WHERE token=s.token RETURNING * INTO s; END IF;
END IF;
-- Issue one durable, non-accredited completion certificate per completed session.
IF s.step>=(result->>'total')::integer AND (result->>'total')::integer>0 AND award_certificate AND s.certificate_snapshot IS NULL THEN
 max_points:=100*(CASE WHEN graph IS NULL THEN (result->>'total')::integer ELSE cardinality(s.route_completed) END);
 UPDATE ghost_private.sessions SET certificate_snapshot=jsonb_build_object('code','CMH-'||upper(replace(gen_random_uuid()::text,'-','')),'team',s.team,'adventure',game_title,'issuedAt',clock_timestamp(),'score',s.score,'maxScore',max_points,'theme',game_theme) WHERE token=s.token RETURNING * INTO s;
END IF;
RETURN (((result #- '{puzzle,events}') #- '{adventure,route_graph}') - ARRAY['story_choices','story_clock','route_completed','route_graph','account_user_id','certificate_snapshot','case_board','ending_snapshot']) || jsonb_build_object('visualTheme',coalesce(game_theme,'classic'),'accountSaved',s.account_user_id IS NOT NULL,'certificate',s.certificate_snapshot,'inventory',inventory_state,'caseBoard',s.case_board,'ending',s.ending_snapshot,'fog',map_state,'storyEvents',story_state,'storyNextMs',CASE WHEN next_story_at IS NULL THEN NULL ELSE greatest(0,ceil(extract(epoch FROM (next_story_at-clock_timestamp()))*1000))::bigint END);
END $$;
REVOKE ALL ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.gm_case_board(p_token uuid,p_kind text,p_id text,p_note text DEFAULT '',p_link text DEFAULT '',p_status text DEFAULT 'unreviewed')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE g jsonb; b jsonb; entry jsonb; path text[]; c jsonb;
BEGIN
-- gm_play enforces code validity, account ownership and session lock.
g:=public.gm_play('resume',p_token,NULL,NULL,NULL,NULL);
IF p_id IS NULL OR length(p_id)>200 OR length(coalesce(p_note,''))>2000 OR length(coalesce(p_link,''))>200 THEN RAISE EXCEPTION 'Invalid case board entry'; END IF;
IF p_kind='item' THEN
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'inventory') e WHERE e->>'id'=p_id) THEN RAISE EXCEPTION 'Evidence has not been unlocked'; END IF;
 IF coalesce(p_link,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'storyEvents') e WHERE e#>>'{character,id}'=p_link) THEN RAISE EXCEPTION 'Contact has not been unlocked'; END IF;
 path:=ARRAY['items',p_id];entry:=jsonb_build_object('note',coalesce(p_note,''),'link',coalesce(p_link,''));
ELSIF p_kind='contact' THEN
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(g->'storyEvents') e WHERE e#>>'{character,id}'=p_id) THEN RAISE EXCEPTION 'Contact has not been unlocked'; END IF;
 IF p_status IS NULL OR p_status NOT IN ('unreviewed','person of interest','cleared') THEN RAISE EXCEPTION 'Invalid review status'; END IF;
 path:=ARRAY['contacts',p_id];entry:=jsonb_build_object('note',coalesce(p_note,''),'status',p_status);
ELSE RAISE EXCEPTION 'Unknown case board action'; END IF;
SELECT case_board INTO b FROM ghost_private.sessions WHERE token=p_token;
b:=jsonb_set(b,path,entry,true);
IF octet_length(b::text)>262144 THEN RAISE EXCEPTION 'Case board is full; shorten or remove notes'; END IF;
UPDATE ghost_private.sessions SET case_board=b WHERE token=p_token;
RETURN b;
END $$;
REVOKE ALL ON FUNCTION public.gm_case_board(uuid,text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_case_board(uuid,text,text,text,text,text) TO anon,authenticated;
COMMIT;
