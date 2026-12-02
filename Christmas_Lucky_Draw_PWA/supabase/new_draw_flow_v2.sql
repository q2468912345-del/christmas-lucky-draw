-- Christmas Lucky Draw v2: registration without numbers, click game, couples and safe sequential draw.
-- This migration preserves existing participant rows and legacy voting data.
begin;

alter table public.participants alter column draw_number drop not null;
alter table public.event_settings
  add column if not exists draw_phase text not null default 'registration'
    check (draw_phase in ('registration','game','ranking','drawing','drawn','voting')),
  add column if not exists game_started_at timestamptz,
  add column if not exists game_ends_at timestamptz,
  add column if not exists draw_started_at timestamptz;

create table if not exists public.draw_couples (
  id bigserial primary key,
  participant_a uuid not null references public.participants(id) on delete cascade,
  participant_b uuid not null references public.participants(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint draw_couples_distinct check (participant_a <> participant_b),
  constraint draw_couples_a_unique unique(participant_a),
  constraint draw_couples_b_unique unique(participant_b)
);
create unique index if not exists draw_couples_no_cross_duplicate
  on public.draw_couples (least(participant_a,participant_b), greatest(participant_a,participant_b));

create table if not exists public.draw_game_results (
  participant_id uuid primary key references public.participants(id) on delete cascade,
  clicks integer not null default 0 check (clicks >= 0),
  submitted_at timestamptz,
  rank integer,
  updated_at timestamptz not null default now()
);
create table if not exists public.draw_assignments (
  participant_id uuid primary key references public.participants(id) on delete cascade,
  gift_number integer not null unique check (gift_number between 1 and 14),
  drawn_by uuid unique references public.participants(id),
  drawn_at timestamptz,
  created_at timestamptz not null default now()
);

-- Isolated virtual event: it never writes to participants, gift_votes or event_settings.
create table if not exists public.draw_test_participants (
  id uuid primary key,
  display_name text not null,
  submitted_gift text not null,
  gift_number integer not null unique check (gift_number between 1 and 14)
);
create table if not exists public.draw_test_couples (
  participant_a uuid not null references public.draw_test_participants(id) on delete cascade,
  participant_b uuid not null references public.draw_test_participants(id) on delete cascade,
  primary key(participant_a),
  unique(participant_b),
  check(participant_a <> participant_b)
);
create table if not exists public.draw_test_game_results (
  participant_id uuid primary key references public.draw_test_participants(id) on delete cascade,
  clicks integer not null default 0 check(clicks >= 0),
  rank integer,
  submitted_at timestamptz
);
create table if not exists public.draw_test_assignments (
  participant_id uuid primary key references public.draw_test_participants(id) on delete cascade,
  drawn_by uuid unique references public.draw_test_participants(id),
  drawn_number integer not null unique check(drawn_number between 1 and 14),
  drawn_at timestamptz
);
create table if not exists public.draw_test_settings (
  id boolean primary key default true check(id),
  phase text not null default 'registration' check(phase in ('registration','game','ranking','drawing','drawn')),
  game_started_at timestamptz,
  game_ends_at timestamptz,
  created_at timestamptz not null default now()
);

alter table public.draw_couples enable row level security;
alter table public.draw_game_results enable row level security;
alter table public.draw_assignments enable row level security;
alter table public.draw_test_participants enable row level security;
alter table public.draw_test_couples enable row level security;
alter table public.draw_test_game_results enable row level security;
alter table public.draw_test_assignments enable row level security;
alter table public.draw_test_settings enable row level security;
revoke all on public.draw_couples,public.draw_game_results,public.draw_assignments,
 public.draw_test_participants,public.draw_test_couples,public.draw_test_game_results,
 public.draw_test_assignments,public.draw_test_settings from anon,authenticated;

-- Replaces registration: no number is assigned or exposed at registration time.
drop function if exists public.draw_number(text,uuid,text);
drop function if exists public.draw_number(text,uuid,text,text);
create or replace function public.register_gift(p_name text,p_participant_id uuid,p_submitted_gift text,p_gift_image_url text default '')
returns json language plpgsql security definer set search_path=public,extensions as $$
declare v_limit integer; v_name text; v_gift text;
begin
 perform pg_advisory_xact_lock(817263);
 select participant_limit into v_limit from public.event_settings where id=true;
 if (select draw_phase from public.event_settings where id=true) <> 'registration' then raise exception '登記階段已結束'; end if;
 if btrim(coalesce(p_name,''))='' or btrim(coalesce(p_submitted_gift,''))='' then raise exception '姓名與禮物名稱皆不可空白'; end if;
 select display_name,submitted_gift into v_name,v_gift from public.participants where id=p_participant_id;
 if v_name is not null then return json_build_object('name',v_name,'gift',v_gift,'registered',true); end if;
 if exists(select 1 from public.participants where name_key=lower(btrim(p_name))) then raise exception '這個姓名已經登記'; end if;
 if (select count(*) from public.participants)>=v_limit then raise exception '登記名額已滿'; end if;
 insert into public.participants(id,display_name,name_key,draw_number,submitted_gift,gift_image_url)
 values(p_participant_id,btrim(p_name),lower(btrim(p_name)),null,btrim(p_submitted_gift),coalesce(p_gift_image_url,''));
 return json_build_object('name',btrim(p_name),'registered',true);
end $$;

create or replace function public.public_event()
returns json language sql security definer set search_path=public,extensions as $$
 select json_build_object(
 'participant_limit',participant_limit,
 'participant_count',(select count(*) from public.participants),
 'draw_completed',draw_completed,
 'draw_phase',draw_phase,
 'game_ends_at',game_ends_at,
 'votes_published',votes_published
 ) from public.event_settings where id=true;
$$;

drop function if exists public.my_draw(uuid);
create function public.my_draw(p_participant_id uuid)
returns table(number integer,name text,submitted_gift text,gift_image_url text,vote_submitted boolean)
language sql security definer set search_path=public as $$
 select p.draw_number,p.display_name,p.submitted_gift,p.gift_image_url,p.vote_submitted
 from public.participants p where p.id=p_participant_id;
$$;

-- Admin-only roster; no gift number is assigned until the game starts.
create or replace function public.admin_list_voters(p_password text)
returns table(participant_id uuid,display_name text,draw_number integer,submitted_gift text,vote_count bigint,vote_submitted boolean)
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 return query select p.id,p.display_name,a.gift_number,p.submitted_gift,
  (select count(*) from public.gift_votes v where v.participant_id=p.id),
  p.vote_submitted
 from public.participants p left join public.draw_assignments a on a.participant_id=p.id
 order by p.created_at,p.id;
end $$;

create or replace function public.admin_start_game(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $$
declare v_total integer; v_limit integer; v_end timestamptz;
begin
 perform pg_advisory_xact_lock(817263);
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 select participant_limit into v_limit from public.event_settings where id=true;
 select count(*) into v_total from public.participants;
 if v_total<>v_limit then raise exception '登記尚未完成：% / %',v_total,v_limit; end if;
 if (select draw_phase from public.event_settings where id=true)<>'registration' then raise exception '目前階段不可啟動小遊戲'; end if;
 -- Hidden gift number mapping is fixed once, in registration order.
 insert into public.draw_assignments(participant_id,gift_number)
 select id,row_number() over(order by created_at,id)::integer from public.participants;
 insert into public.draw_game_results(participant_id)
 select id from public.participants on conflict do nothing;
 v_end:=now()+interval '30 seconds';
 update public.event_settings set draw_phase='game',game_started_at=now(),game_ends_at=v_end where id=true;
 return json_build_object('success',true,'game_ends_at',v_end,'duration_seconds',30);
end $$;

create or replace function public.submit_game_click(p_participant_id uuid)
returns integer language plpgsql security definer set search_path=public as $$
declare v_clicks integer;
begin
 perform pg_advisory_xact_lock(817265);
 if (select draw_phase from public.event_settings where id=true)<>'game' then raise exception '小遊戲尚未開放'; end if;
 if now()>(select game_ends_at from public.event_settings where id=true) then raise exception '小遊戲時間已結束'; end if;
 if not exists(select 1 from public.participants where id=p_participant_id) then raise exception '找不到參加者'; end if;
 update public.draw_game_results set clicks=clicks+1,updated_at=now()
 where participant_id=p_participant_id and submitted_at is null returning clicks into v_clicks;
 if v_clicks is null then raise exception '你的遊戲結果已提交或不存在'; end if;
 return v_clicks;
end $$;

create or replace function public.admin_close_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select draw_phase from public.event_settings where id=true)<>'game' then raise exception '目前不是小遊戲階段'; end if;
 if now()<(select game_ends_at from public.event_settings where id=true) then raise exception '30 秒小遊戲尚未結束'; end if;
 update public.draw_game_results set submitted_at=coalesce(submitted_at,now());
 update public.event_settings set draw_phase='ranking' where id=true;
 return true;
end $$;

create or replace function public.admin_set_couples(p_password text,p_pairs jsonb)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare v_pair jsonb; v_a uuid; v_b uuid;
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select draw_phase from public.event_settings where id=true)<>'registration' then raise exception '小遊戲開始後情侶配對即鎖定'; end if;
 if jsonb_typeof(p_pairs)<>'array' then raise exception '配對資料格式錯誤'; end if;
 if jsonb_array_length(p_pairs)>2 then raise exception '最多設定兩對情侶'; end if;
 delete from public.draw_couples;
 for v_pair in select * from jsonb_array_elements(p_pairs) loop
  v_a:=(v_pair->>0)::uuid; v_b:=(v_pair->>1)::uuid;
  if v_a=v_b then raise exception '不可將同一人配成一對'; end if;
  if not exists(select 1 from public.participants where id=v_a) or not exists(select 1 from public.participants where id=v_b) then raise exception '情侶配對包含無效參加者'; end if;
  if exists(select 1 from public.draw_couples where participant_a in (v_a,v_b) or participant_b in (v_a,v_b)) then raise exception '每位參加者最多只能屬於一對情侶'; end if;
  insert into public.draw_couples(participant_a,participant_b) values(v_a,v_b);
 end loop;
 return true;
end $$;

create or replace function public.admin_ranking(p_password text,p_ordered_ids uuid[])
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare v_total integer;
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select draw_phase from public.event_settings where id=true)<>'ranking' then raise exception '目前不是排名確認階段'; end if;
 select count(*) into v_total from public.participants;
 if coalesce(array_length(p_ordered_ids,1),0)<>v_total or (select count(distinct x) from unnest(p_ordered_ids) x)<>v_total
   or exists(select 1 from unnest(p_ordered_ids) x where not exists(select 1 from public.participants p where p.id=x))
 then raise exception '排名必須完整包含全部參加者且不可重複'; end if;
 update public.draw_game_results r set rank=q.rank
 from (select x as participant_id,ord::integer as rank from unnest(p_ordered_ids) with ordinality u(x,ord)) q
 where r.participant_id=q.participant_id;
 update public.event_settings set draw_phase='drawing',draw_started_at=now() where id=true;
 return true;
end $$;

-- Backtracking existence check: every remaining participant must still be matchable to a legal gift.
create or replace function public.draw_has_full_matching(p_test boolean default false)
returns boolean language plpgsql security definer set search_path=public as $$
declare v_ids uuid[]; v_gifts integer[]; v_id uuid; v_gift integer;
begin
 if p_test then
  select array_agg(p.id order by p.id) into v_ids from public.draw_test_participants p
  where not exists(select 1 from public.draw_test_assignments a where a.participant_id=p.id);
  select array_agg(n order by n) into v_gifts from generate_series(1,14) n
  where not exists(select 1 from public.draw_test_assignments a where a.drawn_number=n);
 else
  select array_agg(p.id order by r.rank) into v_ids from public.participants p
  join public.draw_game_results r on r.participant_id=p.id
  where not exists(select 1 from public.draw_assignments a where a.drawn_by=p.id);
  select array_agg(gift_number order by gift_number) into v_gifts from public.draw_assignments
  where drawn_by is null;
 end if;
 if coalesce(array_length(v_ids,1),0)=0 then return true; end if;
 if coalesce(array_length(v_ids,1),0)<>coalesce(array_length(v_gifts,1),0) then return false; end if;
 -- Conservative exhaustive recursion via a temporary recursive search over bitmasks is handled in helper below.
 return public.draw_matching_search(v_ids,v_gifts,p_test,0,0);
end $$;

create or replace function public.draw_matching_search(p_ids uuid[],p_gifts integer[],p_test boolean,p_depth integer,p_mask bigint)
returns boolean language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_gift integer; v_forbidden uuid[];
begin
 if p_depth>=coalesce(array_length(p_ids,1),0) then return true; end if;
 v_id:=p_ids[p_depth+1];
 if p_test then
  select array_agg(case when participant_a=v_id then participant_b else participant_a end)
   into v_forbidden from public.draw_test_couples where participant_a=v_id or participant_b=v_id;
  if v_forbidden is null then v_forbidden:=array[]::uuid[]; end if;
  for v_gift in select unnest(p_gifts) loop
   if (p_mask & (1::bigint << (v_gift-1)))=0
    and v_gift<>(select gift_number from public.draw_test_participants where id=v_id)
    and not exists(select 1 from public.draw_test_participants p where p.id=any(v_forbidden) and p.gift_number=v_gift)
    and public.draw_matching_search(p_ids,p_gifts,p_test,p_depth+1,p_mask | (1::bigint << (v_gift-1))) then return true; end if;
  end loop;
 else
  select array_agg(case when participant_a=v_id then participant_b else participant_a end)
   into v_forbidden from public.draw_couples where participant_a=v_id or participant_b=v_id;
  if v_forbidden is null then v_forbidden:=array[]::uuid[]; end if;
  for v_gift in select unnest(p_gifts) loop
   if (p_mask & (1::bigint << (v_gift-1)))=0
    and v_gift<>(select gift_number from public.draw_assignments where participant_id=v_id)
    and not exists(select 1 from public.draw_assignments a where a.participant_id=any(v_forbidden) and a.gift_number=v_gift)
    and public.draw_matching_search(p_ids,p_gifts,p_test,p_depth+1,p_mask | (1::bigint << (v_gift-1))) then return true; end if;
  end loop;
 end if;
 return false;
end $$;

create or replace function public.draw_next(p_participant_id uuid)
returns json language plpgsql security definer set search_path=public as $$
declare v_expected uuid; v_gift integer; v_allowed integer[]; v_result integer;
begin
 perform pg_advisory_xact_lock(817263);
 if (select draw_phase from public.event_settings where id=true)<>'drawing' then raise exception '尚未進入逐人抽籤階段'; end if;
 select p.id into v_expected from public.draw_game_results r join public.participants p on p.id=r.participant_id
 where not exists(select 1 from public.draw_assignments a where a.drawn_by=p.id)
 order by r.rank limit 1;
 if v_expected is null then raise exception '所有人已完成抽籤'; end if;
 if v_expected<>p_participant_id then raise exception '還沒輪到你抽籤'; end if;
 select gift_number into v_gift from public.draw_assignments where participant_id=p_participant_id;
 select array_agg(a.gift_number order by a.gift_number) into v_allowed
 from public.draw_assignments a
 where a.drawn_by is null
 and a.gift_number<>v_gift
 and not exists(
  select 1 from public.draw_couples c
  join public.draw_assignments partner on partner.participant_id=case when c.participant_a=p_participant_id then c.participant_b else c.participant_a end
  where (c.participant_a=p_participant_id or c.participant_b=p_participant_id)
    and partner.gift_number=a.gift_number
 );
 if coalesce(array_length(v_allowed,1),0)=0 then raise exception '沒有合法籤號，請聯絡管理員'; end if;
 -- Random candidate is accepted only if a complete legal matching remains afterwards.
 select x into v_result from unnest(v_allowed) x order by random();
 if not public.draw_matching_search(
  (select array_agg(p.id order by r.rank) from public.participants p join public.draw_game_results r on r.participant_id=p.id
   where p.id<>p_participant_id and not exists(select 1 from public.draw_assignments a where a.drawn_by=p.id)),
  (select array_agg(gift_number) from public.draw_assignments where drawn_by is null and gift_number<>v_result),
  false,0,(1::bigint << (v_result-1))
 ) then
  select x into v_result from unnest(v_allowed) x
  where public.draw_matching_search(
   (select array_agg(p.id order by r.rank) from public.participants p join public.draw_game_results r on r.participant_id=p.id
    where p.id<>p_participant_id and not exists(select 1 from public.draw_assignments a where a.drawn_by=p.id)),
   (select array_agg(gift_number) from public.draw_assignments where drawn_by is null and gift_number<>x),
   false,0,(1::bigint << (x-1))
  ) order by random() limit 1;
 end if;
 if v_result is null then raise exception '目前條件無法完成完整抽籤，未寫入任何結果'; end if;
 update public.draw_assignments set drawn_by=p_participant_id,drawn_at=now() where gift_number=v_result;
 if not exists(select 1 from public.draw_assignments where drawn_by is null) then
  update public.event_settings set draw_phase='drawn',draw_completed=true where id=true;
 end if;
 return json_build_object('gift_number',v_result,'completed',(select draw_phase='drawn' from public.event_settings where id=true));
end $$;

create or replace function public.my_draw_status(p_participant_id uuid)
returns json language plpgsql security definer set search_path=public as $$
declare v_rank integer; v_clicks integer; v_assignment integer; v_turn uuid; v_phase text;
begin
 select draw_phase into v_phase from public.event_settings where id=true;
 select rank,clicks into v_rank,v_clicks from public.draw_game_results where participant_id=p_participant_id;
 select gift_number into v_assignment from public.draw_assignments where drawn_by=p_participant_id;
 select p.id into v_turn from public.draw_game_results r join public.participants p on p.id=r.participant_id
 where not exists(select 1 from public.draw_assignments a where a.drawn_by=p.id) order by r.rank limit 1;
 return json_build_object('phase',v_phase,'rank',v_rank,'clicks',v_clicks,'my_drawn_number',v_assignment,'my_turn',v_turn=p_participant_id);
end $$;

create or replace function public.admin_draw_overview(p_password text)
returns table(participant_id uuid,display_name text,submitted_gift text,gift_number integer,clicks integer,game_rank integer,drawn_number integer,drawn boolean,couple_name text)
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 return query
 select p.id,p.display_name,p.submitted_gift,a.gift_number,r.clicks,r.rank,
  (select x.gift_number from public.draw_assignments x where x.drawn_by=p.id),
  exists(select 1 from public.draw_assignments x where x.drawn_by=p.id),
  (select q.display_name from public.draw_couples c join public.participants q on q.id=case when c.participant_a=p.id then c.participant_b else c.participant_a end where c.participant_a=p.id or c.participant_b=p.id)
 from public.participants p left join public.draw_assignments a on a.participant_id=p.id
 left join public.draw_game_results r on r.participant_id=p.id order by r.rank nulls last,p.created_at;
end $$;

-- Seed a complete, isolated virtual 14-person event. Re-running setup resets TEST tables only.
create or replace function public.admin_reset_test_mode(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare i integer; v_ids uuid[];
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 delete from public.draw_test_assignments;
 delete from public.draw_test_game_results;
 delete from public.draw_test_couples;
 delete from public.draw_test_participants;
 insert into public.draw_test_settings(id,phase,game_started_at,game_ends_at) values(true,'registration',null,null)
 on conflict(id) do update set phase='registration',game_started_at=null,game_ends_at=null;
 for i in 1..14 loop
  insert into public.draw_test_participants(id,display_name,submitted_gift,gift_number)
  values(('00000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'測試參加者'||lpad(i::text,2,'0'),'測試禮物'||lpad(i::text,2,'0'),i);
 end loop;
 insert into public.draw_test_couples(participant_a,participant_b)
 values(('00000000-0000-4000-8000-'||lpad('1',12,'0'))::uuid,('00000000-0000-4000-8000-'||lpad('2',12,'0'))::uuid),
       (('00000000-0000-4000-8000-'||lpad('3',12,'0'))::uuid,('00000000-0000-4000-8000-'||lpad('4',12,'0'))::uuid);
 insert into public.draw_test_game_results(participant_id,clicks)
 select id,((14-row_number() over(order by id))::integer*7)%31 from public.draw_test_participants;
 return true;
end $$;

create or replace function public.admin_test_snapshot(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 return json_build_object(
  'phase',(select phase from public.draw_test_settings where id=true),
  'participants',(select json_agg(json_build_object('id',p.id,'name',p.display_name,'gift',p.submitted_gift,'gift_number',p.gift_number,'clicks',coalesce(r.clicks,0),'rank',r.rank,'drawn_number',a.drawn_number) order by p.gift_number) from public.draw_test_participants p left join public.draw_test_game_results r on r.participant_id=p.id left join public.draw_test_assignments a on a.participant_id=p.id),
  'couples',(select json_agg(json_build_array(participant_a,participant_b)) from public.draw_test_couples)
 );
end $$;

create or replace function public.admin_test_start(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 update public.draw_test_settings set phase='game',game_started_at=now(),game_ends_at=now()+interval '30 seconds' where id=true;
 return true;
end $$;

create or replace function public.admin_test_finish_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if now()<(select game_ends_at from public.draw_test_settings where id=true) then raise exception '測試遊戲 30 秒尚未結束'; end if;
 update public.draw_test_game_results set rank=q.rank,submitted_at=now()
 from (select id,row_number() over(order by clicks desc,id)::integer rank from public.draw_test_participants) q
 where draw_test_game_results.participant_id=q.id;
 update public.draw_test_settings set phase='ranking' where id=true;
 return true;
end $$;

create or replace function public.admin_test_draw_all(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $$
declare v_ids uuid[]; v_gifts integer[]; v_id uuid; v_allowed integer[]; v_gift integer; v_done integer:=0;
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select phase from public.draw_test_settings where id=true) not in ('ranking','drawing') then raise exception '測試模式尚未排名'; end if;
 update public.draw_test_settings set phase='drawing' where id=true;
 for v_id in select participant_id from public.draw_test_game_results order by rank loop
  if exists(select 1 from public.draw_test_assignments where participant_id=v_id) then continue; end if;
  select array_agg(gift_number) into v_allowed from public.draw_test_participants p
  where not exists(select 1 from public.draw_test_assignments a where a.drawn_number=p.gift_number)
   and p.gift_number<>(select gift_number from public.draw_test_participants where id=v_id)
   and not exists(select 1 from public.draw_test_couples c join public.draw_test_participants partner on partner.id=case when c.participant_a=v_id then c.participant_b else c.participant_a end where (c.participant_a=v_id or c.participant_b=v_id) and partner.gift_number=p.gift_number);
  select x into v_gift from unnest(coalesce(v_allowed,array[]::integer[])) x
  where public.draw_matching_search(
   (select array_agg(r.participant_id order by r.rank) from public.draw_test_game_results r where not exists(select 1 from public.draw_test_assignments a where a.participant_id=r.participant_id) and r.participant_id<>v_id),
   (select array_agg(p.gift_number) from public.draw_test_participants p where not exists(select 1 from public.draw_test_assignments a where a.drawn_number=p.gift_number) and p.gift_number<>x),
   true,0,(1::bigint << (x-1))
  ) order by random() limit 1;
  if v_gift is null then raise exception '測試抽籤無解，未能完成'; end if;
  insert into public.draw_test_assignments(participant_id,drawn_by,drawn_number,drawn_at) values(v_id,v_id,v_gift,now());
  v_done:=v_done+1;
 end loop;
 update public.draw_test_settings set phase='drawn' where id=true;
 return json_build_object('success',true,'drawn_count',v_done);
end $$;


create or replace function public.admin_test_set_clicks(p_password text,p_results jsonb)
returns boolean language plpgsql security definer set search_path=public,extensions as $
declare v_item jsonb; v_id uuid; v_clicks integer;
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select phase from public.draw_test_settings where id=true)<>'game' then raise exception '測試小遊戲尚未開始'; end if;
 if jsonb_typeof(p_results)<>'array' then raise exception '點擊資料格式錯誤'; end if;
 for v_item in select * from jsonb_array_elements(p_results) loop
  v_id:=(v_item->>'id')::uuid; v_clicks:=(v_item->>'clicks')::integer;
  if v_clicks<0 or v_clicks>100000 then raise exception '點擊數超出範圍'; end if;
  update public.draw_test_game_results set clicks=v_clicks where participant_id=v_id;
  if not found then raise exception '找不到測試參加者'; end if;
 end loop;
 return true;
end $;

create or replace function public.admin_test_set_ranking(p_password text,p_ordered_ids uuid[])
returns boolean language plpgsql security definer set search_path=public,extensions as $
declare v_total integer;
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select phase from public.draw_test_settings where id=true)<>'ranking' then raise exception '測試尚未進入排名階段'; end if;
 select count(*) into v_total from public.draw_test_participants;
 if coalesce(array_length(p_ordered_ids,1),0)<>14 or (select count(distinct x) from unnest(p_ordered_ids) x)<>14
  or exists(select 1 from unnest(p_ordered_ids) x where not exists(select 1 from public.draw_test_participants p where p.id=x))
 then raise exception '排名必須包含全部 14 位測試參加者且不可重複'; end if;
 update public.draw_test_game_results r set rank=q.rank
 from (select x as participant_id,ord::integer rank from unnest(p_ordered_ids) with ordinality u(x,ord)) q
 where r.participant_id=q.participant_id;
 return true;
end $;


create or replace function public.admin_open_voting(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select draw_phase from public.event_settings where id=true)<>'drawn'
  or exists(select 1 from public.draw_assignments where drawn_by is null)
 then raise exception '必須等 14 人全部完成抽籤後才能開放投票'; end if;
 update public.event_settings set draw_phase='voting',draw_completed=true where id=true;
 return true;
end $;


-- Keep legacy admin controls from bypassing the new phase gates.
create or replace function public.admin_complete_draw(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 if (select draw_phase from public.event_settings where id=true)<>'drawn'
  or exists(select 1 from public.draw_assignments where drawn_by is null) then
  raise exception '必須先完成小遊戲及 14 人逐人抽籤';
 end if;
 update public.event_settings set draw_phase='voting',draw_completed=true where id=true;
 return json_build_object('success',true,'voting_open',true);
end $;

create or replace function public.admin_reset_event(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $
begin
 perform pg_advisory_xact_lock(817263);
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 delete from public.participants;
 update public.gift_numbers set gift_name='',updated_at=now();
 update public.event_settings set draw_completed=false,draw_phase='registration',
  game_started_at=null,game_ends_at=null,draw_started_at=null,
  votes_published=false,votes_publish_at=null where id=true;
 return true;
end $;

revoke all on function public.register_gift(text,uuid,text,text) from public;
revoke all on function public.admin_start_game(text) from public;
revoke all on function public.submit_game_click(uuid) from public;
revoke all on function public.admin_close_game(text) from public;
revoke all on function public.admin_set_couples(text,jsonb) from public;
revoke all on function public.admin_ranking(text,uuid[]) from public;
revoke all on function public.draw_matching_search(uuid[],integer[],boolean,integer,bigint) from public;
revoke all on function public.draw_has_full_matching(boolean) from public;
revoke all on function public.draw_next(uuid) from public;
revoke all on function public.my_draw_status(uuid) from public;
revoke all on function public.admin_draw_overview(text) from public;
revoke all on function public.admin_reset_test_mode(text) from public;
revoke all on function public.admin_test_snapshot(text) from public;
revoke all on function public.admin_test_start(text) from public;
revoke all on function public.admin_test_finish_game(text) from public;
revoke all on function public.admin_test_draw_all(text) from public;\nrevoke all on function public.admin_open_voting(text) from public;\nrevoke all on function public.admin_test_set_clicks(text,jsonb) from public;\nrevoke all on function public.admin_test_set_ranking(text,uuid[]) from public;
grant execute on function public.register_gift(text,uuid,text,text),public.admin_start_game(text),
 public.submit_game_click(uuid),public.admin_close_game(text),public.admin_set_couples(text,jsonb),
 public.admin_ranking(text,uuid[]),public.draw_next(uuid),public.my_draw_status(uuid),
 public.admin_draw_overview(text),public.admin_reset_test_mode(text),public.admin_test_snapshot(text),
 public.admin_test_start(text),public.admin_test_finish_game(text),public.admin_test_draw_all(text),\n public.admin_test_set_clicks(text,jsonb),public.admin_test_set_ranking(text,uuid[]),public.admin_open_voting(text)
 to anon,authenticated;

commit;
