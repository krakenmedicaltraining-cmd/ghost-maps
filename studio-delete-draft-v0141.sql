BEGIN;
-- Delete only an owned, unlinked private cloud draft. Publishing uses the same row lock.
CREATE OR REPLACE FUNCTION public.gm_studio_delete_draft(p_draft_id uuid,p_version integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d public.gm_studio_drafts%rowtype;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in to delete a draft'; END IF;
 SELECT * INTO d FROM public.gm_studio_drafts WHERE id=p_draft_id AND owner_id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Draft not found or not owned by you'; END IF;
 IF d.version IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'Draft changed elsewhere. Refresh the list before deleting'; END IF;
 IF EXISTS(SELECT 1 FROM ghost_private.adventures WHERE studio_draft_id=d.id) THEN
  RAISE EXCEPTION 'This draft is linked to a published or archived adventure. Manage the release in Publishing before deleting the draft';
 END IF;
 DELETE FROM public.gm_studio_drafts WHERE id=d.id AND owner_id=auth.uid();
 RETURN jsonb_build_object('deleted',true,'id',d.id);
END;
$$;
REVOKE ALL ON FUNCTION public.gm_studio_delete_draft(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gm_studio_delete_draft(uuid,integer) TO authenticated;
COMMIT;
