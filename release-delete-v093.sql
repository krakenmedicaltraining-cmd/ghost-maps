BEGIN;
-- v0.9.3: allow permanent deletion of unsold games with non-purchase codes and sessions.
-- No order, fulfilment or Studio draft is deleted.
CREATE OR REPLACE FUNCTION public.gm_studio_releases(p_action text DEFAULT 'list',p_id bigint DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a ghost_private.adventures%rowtype; codes_count integer; teams_count integer; listing_count integer; draft_id uuid; doc jsonb; ref record; referenced boolean; target_filter text;
BEGIN
IF NOT EXISTS(SELECT 1 FROM ghost_private.admins WHERE user_id=auth.uid()) THEN RAISE EXCEPTION 'Admin access required'; END IF;
IF p_action='list' THEN
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
 'id',a1.id,'title',a1.title,'town',a1.town,'published',a1.published,'archived',a1.archived_at IS NOT NULL,
 'draft_id',a1.studio_draft_id,'version',a1.studio_version,
 'can_open',EXISTS(SELECT 1 FROM public.gm_studio_drafts d WHERE d.id=a1.studio_draft_id AND d.owner_id=auth.uid()),
 'codes',(SELECT count(*) FROM ghost_private.codes c WHERE c.adventure_id=a1.id),
 'teams',(SELECT count(*) FROM ghost_private.sessions ss JOIN ghost_private.codes c ON c.code=ss.code WHERE c.adventure_id=a1.id),
 'listings',(SELECT count(*) FROM public.gm_catalogue l WHERE l.game_id=a1.id),
 'active_listings',(SELECT count(*) FROM public.gm_catalogue l WHERE l.game_id=a1.id AND (l.status IN ('coming_soon','preview') OR l.test_checkout_enabled)),
 'order_items',(SELECT count(*) FROM public.gm_order_items oi JOIN public.gm_catalogue l ON l.id=oi.listing_id WHERE l.game_id=a1.id),
 'fulfilments',(SELECT count(*) FROM public.gm_test_fulfilments f WHERE f.adventure_id=a1.id OR EXISTS(SELECT 1 FROM ghost_private.codes c WHERE c.adventure_id=a1.id AND c.code=f.access_code))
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
 -- A manual code is not an order. Lock gameplay and commerce tables before
 -- checking references so no concurrent purchase/redemption can be lost.
 LOCK TABLE public.gm_catalogue,public.gm_order_items,public.gm_test_fulfilments,
   ghost_private.codes,ghost_private.sessions,ghost_private.discoveries,ghost_private.story_attempts
   IN SHARE ROW EXCLUSIVE MODE;
 SELECT count(*) INTO codes_count FROM ghost_private.codes WHERE adventure_id=p_id;
 SELECT count(*) INTO teams_count FROM ghost_private.sessions ss JOIN ghost_private.codes c ON c.code=ss.code WHERE c.adventure_id=p_id;
 SELECT count(*) INTO listing_count FROM public.gm_catalogue WHERE game_id=p_id;
 IF EXISTS(SELECT 1 FROM public.gm_test_fulfilments f WHERE f.adventure_id=p_id OR EXISTS(
   SELECT 1 FROM ghost_private.codes c WHERE c.adventure_id=p_id AND c.code=f.access_code))
 OR EXISTS(SELECT 1 FROM public.gm_order_items oi JOIN public.gm_catalogue l ON l.id=oi.listing_id WHERE l.game_id=p_id)
 THEN RAISE EXCEPTION 'This game has order or fulfilment records. Archive instead; no records were deleted.'; END IF;
 IF EXISTS(SELECT 1 FROM public.gm_catalogue l WHERE l.game_id=p_id AND (l.status IN ('coming_soon','preview') OR l.test_checkout_enabled)) THEN RAISE EXCEPTION 'Archive this game first to close public listings and checkout, then delete it.'; END IF;
 -- Protect future commerce integrations, even if they use cascading FKs.
 FOR ref IN
 SELECT con.confrelid AS parent_oid,con.conrelid AS child_oid,ns.nspname AS child_schema,
  cl.relname AS child_table,pns.nspname AS parent_schema,pcl.relname AS parent_table,
  string_agg(format('f.%I=k.%I',ca.attname,pa.attname),' AND ' ORDER BY ck.ord) AS joins
 FROM pg_catalog.pg_constraint con
 JOIN pg_catalog.pg_class cl ON cl.oid=con.conrelid
 JOIN pg_catalog.pg_namespace ns ON ns.oid=cl.relnamespace
 JOIN pg_catalog.pg_class pcl ON pcl.oid=con.confrelid
 JOIN pg_catalog.pg_namespace pns ON pns.oid=pcl.relnamespace
 CROSS JOIN LATERAL unnest(con.conkey) WITH ORDINALITY AS ck(attnum,ord)
 JOIN LATERAL unnest(con.confkey) WITH ORDINALITY AS pk(attnum,ord) ON pk.ord=ck.ord
 JOIN pg_catalog.pg_attribute ca ON ca.attrelid=con.conrelid AND ca.attnum=ck.attnum
 JOIN pg_catalog.pg_attribute pa ON pa.attrelid=con.confrelid AND pa.attnum=pk.attnum
 WHERE con.contype='f'
 AND con.confrelid IN ('ghost_private.adventures'::regclass,'ghost_private.puzzles'::regclass,'ghost_private.codes'::regclass,'ghost_private.sessions'::regclass,'ghost_private.discoveries'::regclass,'ghost_private.story_attempts'::regclass)
 AND NOT (ns.nspname='ghost_private' AND cl.relname IN ('puzzles','codes','sessions','discoveries','story_attempts'))
 AND NOT (ns.nspname='public' AND cl.relname='gm_catalogue')
 GROUP BY con.oid,con.confrelid,con.conrelid,ns.nspname,cl.relname,pns.nspname,pcl.relname
 LOOP
   target_filter:=CASE ref.parent_table
    WHEN 'adventures' THEN 'k.id=$1'
    WHEN 'puzzles' THEN 'k.adventure_id=$1'
    WHEN 'codes' THEN 'k.adventure_id=$1'
    WHEN 'sessions' THEN 'EXISTS(SELECT 1 FROM ghost_private.codes c WHERE c.code=k.code AND c.adventure_id=$1)'
    ELSE 'EXISTS(SELECT 1 FROM ghost_private.sessions s JOIN ghost_private.codes c ON c.code=s.code WHERE s.token=k.token AND c.adventure_id=$1)' END;
   EXECUTE format('LOCK TABLE %I.%I IN SHARE ROW EXCLUSIVE MODE',ref.child_schema,ref.child_table);
   EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I f JOIN %I.%I k ON %s WHERE %s)',ref.child_schema,ref.child_table,ref.parent_schema,ref.parent_table,ref.joins,target_filter)
    INTO referenced USING p_id;
   IF referenced THEN RAISE EXCEPTION 'This game has related records in %. Archive instead.',ref.child_table; END IF;
 END LOOP;
 -- Also keep direct game/code references in business tables without FKs.
 FOR ref IN
 SELECT col.table_schema,col.table_name,col.column_name,col.data_type FROM information_schema.columns col
 JOIN information_schema.tables t ON t.table_schema=col.table_schema AND t.table_name=col.table_name AND t.table_type='BASE TABLE'
 WHERE col.table_schema IN ('public','ghost_private')
 AND ((col.column_name IN ('game_id','adventure_id','game_id_snapshot','adventure_id_snapshot') AND col.data_type IN ('smallint','integer','bigint'))
 OR (col.column_name IN ('code','access_code','code_snapshot','access_code_snapshot') AND col.data_type IN ('text','character varying','character')))
 AND NOT(col.table_schema='ghost_private' AND col.table_name IN ('puzzles','codes','sessions','discoveries','story_attempts'))
 AND NOT(col.table_schema='public' AND col.table_name='gm_catalogue')
 LOOP
   IF ref.column_name IN ('code','access_code','code_snapshot','access_code_snapshot') THEN
    EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I t JOIN ghost_private.codes c ON c.code=t.%I WHERE c.adventure_id=$1)',ref.table_schema,ref.table_name,ref.column_name) INTO referenced USING p_id;
   ELSE
    EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I WHERE %I=$1)',ref.table_schema,ref.table_name,ref.column_name) INTO referenced USING p_id;
   END IF;
   IF referenced THEN RAISE EXCEPTION 'This game has related business records in %. Archive instead.',ref.table_name; END IF;
 END LOOP;
 -- A catalogue listing with no orders may be safely detached and hidden;
 -- retain the marketing record and the Studio draft.
 UPDATE public.gm_catalogue SET game_id=NULL,status='unavailable',test_checkout_enabled=false,updated_at=now() WHERE game_id=p_id;
 DELETE FROM ghost_private.story_attempts t USING ghost_private.sessions s,ghost_private.codes c WHERE t.token=s.token AND s.code=c.code AND c.adventure_id=p_id;
 DELETE FROM ghost_private.discoveries d USING ghost_private.sessions s,ghost_private.codes c WHERE d.token=s.token AND s.code=c.code AND c.adventure_id=p_id;
 DELETE FROM ghost_private.sessions s USING ghost_private.codes c WHERE s.code=c.code AND c.adventure_id=p_id;
 DELETE FROM ghost_private.codes WHERE adventure_id=p_id;
 DELETE FROM ghost_private.puzzles WHERE adventure_id=p_id;
 DELETE FROM ghost_private.adventures WHERE id=p_id;
 RETURN jsonb_build_object('ok',true,'id',p_id,'deleted_codes',codes_count,'deleted_teams',teams_count,'detached_listings',listing_count);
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


COMMIT;
