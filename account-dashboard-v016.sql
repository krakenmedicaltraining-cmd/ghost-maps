-- City Mystery Hunt v0.16: player dashboard, avatars and certificate library.
-- Run after game-experience-v011.sql and existing story/puzzle migrations.
BEGIN;
ALTER TABLE public.gm_customer_profiles ADD COLUMN IF NOT EXISTS avatar text NOT NULL DEFAULT '';
ALTER TABLE public.gm_customer_profiles DROP CONSTRAINT IF EXISTS gm_customer_avatar_format;
ALTER TABLE public.gm_customer_profiles ADD CONSTRAINT gm_customer_avatar_format CHECK (
  char_length(avatar)<=180000 AND (
  avatar IN ('','compass','detective','ghost','treasure','spy','mountain','lock','star')
  OR avatar ~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+={0,2}$'
  )
);
-- Existing profile RLS policies remain unchanged, and game records are still scoped to auth.uid().
CREATE OR REPLACE FUNCTION public.gm_account_games(p_action text DEFAULT 'list',p_token uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid:=auth.uid(); s ghost_private.sessions%rowtype; games jsonb;
BEGIN
IF uid IS NULL THEN RAISE EXCEPTION 'Sign in to save or resume adventures'; END IF;
IF p_action='claim' THEN
 SELECT * INTO s FROM ghost_private.sessions WHERE token=p_token FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Guest adventure not found'; END IF;
 IF s.account_user_id IS NOT NULL AND s.account_user_id IS DISTINCT FROM uid THEN RAISE EXCEPTION 'This adventure is already saved to a different account'; END IF;
 IF NOT EXISTS(SELECT 1 FROM ghost_private.codes c WHERE c.code=s.code AND c.enabled) THEN RAISE EXCEPTION 'Access revoked'; END IF;
 UPDATE ghost_private.sessions SET account_user_id=uid WHERE token=s.token;
 RETURN jsonb_build_object('ok',true);
ELSIF p_action='list' THEN
 SELECT coalesce(jsonb_agg(jsonb_build_object('token',CASE WHEN c.enabled THEN ss.token ELSE NULL END,'title',a.title,'town',a.town,'team',ss.team,'score',ss.score,'completed',CASE WHEN a.route_graph IS NULL THEN least(ss.step,n.total) ELSE cardinality(ss.route_completed) END,'finished',ss.step>=n.total,'enabled',c.enabled,'certificate',ss.certificate_snapshot IS NOT NULL,'createdAt',ss.created_at,'total',n.total,'adventureId',a.id,'listingId',listing.id,'thumbnail',listing.cover_url,'certificateSnapshot',ss.certificate_snapshot) ORDER BY ss.created_at DESC),'[]'::jsonb)
 INTO games FROM ghost_private.sessions ss JOIN ghost_private.codes c ON c.code=ss.code JOIN ghost_private.adventures a ON a.id=c.adventure_id CROSS JOIN LATERAL (SELECT count(*)::integer AS total FROM ghost_private.puzzles p WHERE p.adventure_id=a.id) n LEFT JOIN LATERAL (SELECT l.id,l.cover_url FROM public.gm_catalogue l WHERE l.game_id=a.id ORDER BY (coalesce(l.cover_url,'')<>'') DESC, l.id LIMIT 1) listing ON true WHERE ss.account_user_id=uid;
 RETURN jsonb_build_object('games',games);
ELSE RAISE EXCEPTION 'Unknown account game action'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.gm_account_games(text,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_account_games(text,uuid) TO authenticated;
COMMIT;
