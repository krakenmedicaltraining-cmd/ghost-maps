-- Run once in a fresh Ghost Maps Supabase project.
begin;
create schema if not exists ghost_private;
revoke all on schema ghost_private from public, anon, authenticated;
create table ghost_private.adventures(id bigint generated always as identity primary key, title text not null);
create table ghost_private.puzzles(adventure_id bigint references ghost_private.adventures, step int check(step>=0), title text not null, location text not null, story text not null, question text not null, answers text[] not null, hint text not null, evidence text not null, primary key(adventure_id,step));
create table ghost_private.codes(code text primary key, adventure_id bigint not null references ghost_private.adventures, enabled boolean not null default true, expires_at timestamptz);
create table ghost_private.sessions(token uuid primary key default gen_random_uuid(), code text unique not null references ghost_private.codes, team text not null, step int not null default 0, score int not null default 0, hinted boolean not null default false, created_at timestamptz default now());
insert into ghost_private.adventures(title) values ('The Alnwick Files');
insert into ghost_private.puzzles values
(1,0,'The Watcher’s Gate','Bondgate Tower','A fictional investigator left a note about the word GATE.','Rearrange GATE to name a period of time (three letters).',array['age'],'Think of how old something is.','AGE'),
(1,1,'The Silent Witness','Market Place','A coded fictional message reads: 19–8–1–4–15–23.','Decode the message.',array['shadow'],'A = 1, B = 2.','SHADOW'),
(1,2,'The Final File','Alnwick town centre','Your evidence points to something that follows you in light.','What is it?',array['shadow','a shadow'],'Check your evidence journal.','CASE SOLVED');
create function public.gm_play(p_action text,p_token uuid default null,p_code text default null,p_team text default null,p_answer text default null,p_step int default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s ghost_private.sessions%rowtype; c ghost_private.codes%rowtype; p ghost_private.puzzles%rowtype; total int; msg text := ''; journal jsonb;
begin
if p_action='start' then
 if p_team is null or length(trim(p_team)) not between 1 and 60 then raise exception 'Invalid team name'; end if;
 select * into c from ghost_private.codes where code=upper(trim(p_code)) and enabled and (expires_at is null or expires_at>now()) for update;
 if not found then raise exception 'Invalid or expired access code'; end if;
 if exists(select 1 from ghost_private.sessions where code=c.code) then raise exception 'Code already redeemed. Resume on original device.'; end if;
 insert into ghost_private.sessions(code,team) values(c.code,trim(p_team)) returning * into s;
else
 select * into s from ghost_private.sessions where token=p_token for update;
 if not found then raise exception 'Session not found'; end if;
 select * into c from ghost_private.codes where code=s.code and enabled;
 if not found then raise exception 'Access revoked'; end if;
end if;
select count(*) into total from ghost_private.puzzles where adventure_id=c.adventure_id;
select * into p from ghost_private.puzzles where adventure_id=c.adventure_id and step=s.step;
if p_action in ('hint','answer') and s.step<total then
 if p_step is distinct from s.step then raise exception 'Checkpoint changed. Resume case.'; end if;
 if p_action='hint' then s.hinted:=true; msg:=p.hint;
 elsif lower(trim(coalesce(p_answer,'')))=any(p.answers) then s.score:=s.score+case when s.hinted then 75 else 100 end; s.step:=s.step+1; s.hinted:=false;
 else msg:='Not quite. Try again or request a hint.'; end if;
 update ghost_private.sessions set step=s.step,score=s.score,hinted=s.hinted where token=s.token;
end if;
select * into p from ghost_private.puzzles where adventure_id=c.adventure_id and step=s.step;
select coalesce(jsonb_agg(evidence order by step),'[]'::jsonb) into journal from ghost_private.puzzles where adventure_id=c.adventure_id and step<s.step;
return jsonb_build_object('token',s.token,'team',s.team,'step',s.step,'score',s.score,'total',total,'message',msg,'journal',journal,'puzzle',case when s.step<total then jsonb_build_object('title',p.title,'location',p.location,'story',p.story,'question',p.question) else null end);
end; $$;
revoke all on function public.gm_play(text,uuid,text,text,text,int) from public;
grant execute on function public.gm_play(text,uuid,text,text,text,int) to anon, authenticated;
commit;
