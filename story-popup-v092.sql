BEGIN;
-- v0.9.2: repair event delivery without replacing the v0.9.1 publishing functions.
ALTER TABLE ghost_private.puzzles ADD COLUMN IF NOT EXISTS events jsonb DEFAULT '[]'::jsonb;
CREATE TABLE IF NOT EXISTS ghost_private.story_attempts (
 token uuid NOT NULL REFERENCES ghost_private.sessions(token) ON DELETE CASCADE,
 step integer NOT NULL,
 PRIMARY KEY(token,step)
);
ALTER TABLE ghost_private.story_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ghost_private.story_attempts FROM PUBLIC,anon,authenticated;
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

-- Diagnostic: check whether events were actually published to each game ID.
SELECT a.id AS game_id,a.title AS adventure,q.step,q.title AS checkpoint,q.activation,
 count(v.ev) AS published_events,
 coalesce(string_agg((v.ev->>'trigger')||' / '||(v.ev->>'type'),', ' ORDER BY v.ord),'None') AS event_triggers
FROM ghost_private.adventures a JOIN ghost_private.puzzles q ON q.adventure_id=a.id
LEFT JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.events)='array' THEN q.events ELSE '[]'::jsonb END) WITH ORDINALITY AS v(ev,ord) ON true
WHERE a.published
GROUP BY a.id,a.title,q.step,q.title,q.activation ORDER BY a.id DESC,q.step;
