BEGIN;
CREATE OR REPLACE FUNCTION public.gm_discover(p_token uuid,p_step integer,p_lat double precision,p_lng double precision,p_accuracy double precision)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s ghost_private.sessions%rowtype; p ghost_private.puzzles%rowtype; d double precision;
BEGIN
SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
IF NOT FOUND OR s.step IS DISTINCT FROM p_step THEN RAISE EXCEPTION 'Invalid session or checkpoint'; END IF;
SELECT q.* INTO p FROM ghost_private.puzzles q JOIN ghost_private.codes c ON c.adventure_id=q.adventure_id WHERE c.code=s.code AND c.enabled AND q.step=s.step;
IF NOT FOUND THEN RAISE EXCEPTION 'Checkpoint unavailable'; END IF;
IF p.activation<>'gps' THEN RETURN jsonb_build_object('discovered',true); END IF;
IF EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=s.token AND step=s.step) THEN RETURN jsonb_build_object('discovered',true); END IF;
IF p_lat IS NULL OR p_lng IS NULL OR p_accuracy IS NULL OR NOT(p_lat BETWEEN -90 AND 90 AND p_lng BETWEEN -180 AND 180 AND p_accuracy BETWEEN 0 AND least(50,p.radius)) OR p.latitude IS NULL OR p.longitude IS NULL THEN RETURN jsonb_build_object('discovered',false); END IF;
d:=12742000*asin(sqrt(least(1,greatest(0,power(sin(radians(p.latitude-p_lat)/2),2)+cos(radians(p_lat))*cos(radians(p.latitude))*power(sin(radians(p.longitude-p_lng)/2),2)))));
IF d>p.radius THEN RETURN jsonb_build_object('discovered',false); END IF;
INSERT INTO ghost_private.discoveries(token,step) VALUES(s.token,s.step) ON CONFLICT DO NOTHING;
RETURN jsonb_build_object('discovered',true);
END $$;
REVOKE ALL ON FUNCTION public.gm_discover(uuid,integer,double precision,double precision,double precision) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_discover(uuid,integer,double precision,double precision,double precision) TO anon,authenticated;
-- Preserve the installed gameplay implementation and add a guarded wrapper.
ALTER FUNCTION public.gm_play(text,uuid,text,text,text,integer) RENAME TO gm_play_core_v083;
REVOKE ALL ON FUNCTION public.gm_play_core_v083(text,uuid,text,text,text,integer) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.gm_play(p_action text,p_token uuid DEFAULT NULL,p_code text DEFAULT NULL,p_team text DEFAULT NULL,p_answer text DEFAULT NULL,p_step integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s ghost_private.sessions%rowtype; result jsonb; unlocked boolean;
BEGIN
IF p_action IS NULL OR p_action NOT IN ('start','resume','hint','answer') THEN RAISE EXCEPTION 'Unknown action'; END IF;
IF p_action IN ('hint','answer') THEN
SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
IF EXISTS(SELECT 1 FROM ghost_private.puzzles p JOIN ghost_private.codes c ON c.adventure_id=p.adventure_id WHERE c.code=s.code AND p.step=s.step AND p.activation='gps') AND NOT EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=s.token AND step=s.step) THEN RAISE EXCEPTION 'Discover the location first'; END IF;
END IF;
result:=public.gm_play_core_v083(p_action,p_token,p_code,p_team,p_answer,p_step);
IF jsonb_typeof(result->'puzzle')='object' THEN
unlocked:=coalesce(result#>>'{puzzle,activation}','manual')<>'gps' OR EXISTS(SELECT 1 FROM ghost_private.discoveries WHERE token=(result->>'token')::uuid AND step=(result->>'step')::integer);
result:=jsonb_set(result,'{puzzle,discovered}',to_jsonb(unlocked));
IF NOT unlocked THEN result:=jsonb_set(jsonb_set(result,'{puzzle,story}','""'::jsonb),'{puzzle,question}','""'::jsonb); END IF;
END IF;
RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gm_play(text,uuid,text,text,text,integer) TO anon,authenticated;
COMMIT;