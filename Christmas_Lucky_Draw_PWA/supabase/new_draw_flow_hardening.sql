-- Christmas Lucky Draw: additive hardening migration
-- Apply AFTER the previously supplied new-flow SQL. This migration does not drop existing data.
begin;

alter table public.event_settings
  add column if not exists registration_closed boolean not null default false,
  add column if not exists game_started boolean not null default false,
  add column if not exists game_closed boolean not null default false,
  add column if not exists ranking_confirmed boolean not null default false,
  add column if not exists draw_started boolean not null default false,
  add column if not exists draw_finished boolean not null default false,
  add column if not exists voting_open boolean not null default false,
  add column if not exists game_deadline timestamptz;

alter table public.participants
  add column if not exists submitted_gift text;

alter table public.draw_couples
  add column if not exists created_at timestamptz not null default now();

-- Keep gift ownership separate from draw order.
create table if not exists public.draw_sequence (
  participant_id uuid primary key references public.participants(id) on delete cascade,
  ranking integer not null unique check (ranking > 0)
);


-- A participant may appear in either side of exactly one couple.
create or replace function public.enforce_unique_draw_couple_member()
returns trigger language plpgsql as $$
begin
  if new.participant_a = new.participant_b then
    raise exception '不可將自己設定為情侶';
  end if;
  if tg_op='UPDATE' then
    if exists (
      select 1 from public.draw_couples c
      where (c.participant_a,c.participant_b) is distinct from (old.participant_a,old.participant_b)
        and (c.participant_a in (new.participant_a,new.participant_b)
          or c.participant_b in (new.participant_a,new.participant_b))
    ) then raise exception '同一位參加者不可重複配對'; end if;
  else
    if exists (
      select 1 from public.draw_couples c
      where c.participant_a in (new.participant_a,new.participant_b)
         or c.participant_b in (new.participant_a,new.participant_b)
    ) then raise exception '同一位參加者不可重複配對'; end if;
  end if;
  return new;
end $$;

-- Returns true only when every remaining participant can be assigned a distinct
-- legal gift number. Backtracking always branches on the participant with fewest choices.
create or replace function public.draw_can_complete(p_people uuid[], p_gifts integer[])
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare
  v_person uuid;
  v_partner uuid;
  v_gift integer;
  v_left_people uuid[];
  v_left_gifts integer[];
begin
  if coalesce(array_length(p_people,1),0)=0 then return true; end if;
  if coalesce(array_length(p_gifts,1),0) <> array_length(p_people,1) then return false; end if;

  -- Choose the remaining participant with the fewest legal gifts first.
  select p.id into v_person
  from unnest(p_people) p(id)
  order by (
    select count(*) from unnest(p_gifts) g(n)
    where g.n <> (select m.gift_number from public.draw_gift_mapping m where m.participant_id=p.id)
      and not exists (
        select 1 from public.draw_couples c
        join public.draw_gift_mapping m
          on m.participant_id = case when c.participant_a=p.id then c.participant_b else c.participant_a end
        where p.id in (c.participant_a,c.participant_b) and m.gift_number=g.n
      )
  ) asc
  limit 1;

  select case when c.participant_a=v_person then c.participant_b else c.participant_a end
    into v_partner
  from public.draw_couples c
  where v_person in (c.participant_a,c.participant_b)
  limit 1;

  foreach v_gift in array p_gifts loop
    if v_gift <> (select gift_number from public.draw_gift_mapping where participant_id=v_person)
       and (v_partner is null or v_gift <> (select gift_number from public.draw_gift_mapping where participant_id=v_partner)) then
      v_left_people := array_remove(p_people,v_person);
      v_left_gifts := array_remove(p_gifts,v_gift);
      if public.draw_can_complete(v_left_people,v_left_gifts) then return true; end if;
    end if;
  end loop;
  return false;
end $$;


-- Registration records name + prepared gift only; draw_number remains NULL.
create or replace function public.draw_number(p_name text,p_participant_id uuid,p_submitted_gift text)
returns json language plpgsql security definer set search_path=public,extensions as $$
declare v_limit integer; v_count integer; v_name text; v_gift text;
begin
  perform pg_advisory_xact_lock(817263);
  select participant_limit into v_limit from public.event_settings where id=true;
  if exists(select 1 from public.event_settings where id=true and registration_closed) then
    raise exception '登記已截止';
  end if;
  v_name:=trim(coalesce(p_name,''));
  v_gift:=trim(coalesce(p_submitted_gift,''));
  if v_name='' or v_gift='' then raise exception '姓名與禮物名稱不可空白'; end if;
  if exists(select 1 from public.participants where id=p_participant_id) then
    update public.participants set display_name=v_name,submitted_gift=v_gift
      where id=p_participant_id and draw_number is null;
    return json_build_object('id',p_participant_id,'name',v_name,'gift',v_gift,'registered',true);
  end if;
  select count(*) into v_count from public.participants;
  if v_count>=v_limit then raise exception '登記名額已滿'; end if;
  if exists(select 1 from public.participants where name_key=lower(v_name)) then
    raise exception '此姓名已登記';
  end if;
  insert into public.participants(id,display_name,name_key,submitted_gift,draw_number)
  values(p_participant_id,v_name,lower(v_name),v_gift,null);
  return json_build_object('id',p_participant_id,'name',v_name,'gift',v_gift,'registered',true);
end $$;

create or replace function public.admin_set_couples(p_password text,p_pairs jsonb)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare v_pair jsonb; v_a uuid; v_b uuid;
begin
  perform pg_advisory_xact_lock(817264);
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if exists(select 1 from public.event_settings where id=true and (game_started or ranking_confirmed or draw_started)) then
    raise exception '小遊戲開始後不可再修改情侶配對';
  end if;
  if jsonb_typeof(p_pairs) <> 'array' then raise exception '配對資料格式錯誤'; end if;
  if jsonb_array_length(p_pairs) > 7 then raise exception '最多只能設定七對'; end if;
  delete from public.draw_couples;
  for v_pair in select value from jsonb_array_elements(p_pairs) loop
    v_a := (v_pair->>'participant_a')::uuid;
    v_b := (v_pair->>'participant_b')::uuid;
    if v_a=v_b then raise exception '不可與自己配對'; end if;
    if not exists(select 1 from public.participants where id=v_a)
       or not exists(select 1 from public.participants where id=v_b) then
      raise exception '情侶配對包含不存在的參加者';
    end if;
    insert into public.draw_couples(participant_a,participant_b) values(v_a,v_b);
  end loop;
  return true;
end $$;


create or replace function public.admin_list_couples(p_password text)
returns table(participant_a uuid,participant_b uuid,name_a text,name_b text)
language plpgsql security definer set search_path=public as $$
begin
 if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
 return query select c.participant_a,c.participant_b,a.display_name,b.display_name
 from public.draw_couples c
 join public.participants a on a.id=c.participant_a
 join public.participants b on b.id=c.participant_b;
end $$;

-- PostgreSQL cannot change an existing function's return type via CREATE OR REPLACE.
-- Drop only this RPC definition; no participant or gift data is affected.
drop function if exists public.admin_start_game(text);

create function public.admin_start_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare v_limit int;
begin
  perform pg_advisory_xact_lock(817264);
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  select participant_limit into v_limit from public.event_settings where id=true;
  if (select count(*) from public.participants) <> v_limit then raise exception '尚未完成全部參加者登記'; end if;
  update public.event_settings set registration_closed=true,game_started=true,game_closed=false,
    game_deadline=now()+interval '30 seconds' where id=true;
  return true;
end $$;

create or replace function public.submit_game_click(p_participant_id uuid)
returns integer language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
  if not exists(select 1 from public.event_settings where id=true and game_started and not game_closed and game_deadline>now()) then
    raise exception '目前不是小遊戲計時期間';
  end if;
  if not exists(select 1 from public.participants where id=p_participant_id) then raise exception '參加者不存在'; end if;
  insert into public.draw_game_results(participant_id,click_count)
  values(p_participant_id,1)
  on conflict(participant_id) do update set click_count=public.draw_game_results.click_count+1
  returning click_count into v_count;
  return v_count;
end $$;

create or replace function public.admin_close_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  update public.event_settings set game_closed=true where id=true and game_started;
  return true;
end $$;

-- OUT parameter row types cannot be changed with CREATE OR REPLACE.
drop function if exists public.admin_ranking(text);

create function public.admin_ranking(p_password text)
returns table(participant_id uuid,display_name text,submitted_gift text,click_count integer,ranking integer)
language plpgsql security definer set search_path=public as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  return query select p.id,p.display_name,p.submitted_gift,coalesce(g.click_count,0),g.ranking
  from public.participants p left join public.draw_game_results g on g.participant_id=p.id
  order by coalesce(g.ranking,999),coalesce(g.click_count,0) desc,p.created_at;
end $$;

create or replace function public.admin_set_ranking(p_password text,p_participant_id uuid,p_ranking integer)
returns boolean language plpgsql security definer set search_path=public as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if exists(select 1 from public.event_settings where id=true and (ranking_confirmed or draw_started)) then raise exception '排名已鎖定'; end if;
  if p_ranking<1 or p_ranking>(select participant_limit from public.event_settings where id=true) then raise exception '排名超出範圍'; end if;
  update public.draw_game_results set ranking=p_ranking where participant_id=p_participant_id;
  if not found then insert into public.draw_game_results(participant_id,click_count,ranking) values(p_participant_id,0,p_ranking); end if;
  return true;
end $$;

-- Drop the prior RPC because its OUT/return type differs.
drop function if exists public.admin_confirm_ranking(text);

create function public.admin_confirm_ranking(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare v_limit int;
begin
  perform pg_advisory_xact_lock(817264);
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.event_settings where id=true and game_closed) then raise exception '請先結束小遊戲'; end if;
  select participant_limit into v_limit from public.event_settings where id=true;
  if (select count(*) from public.draw_game_results where ranking between 1 and v_limit)<>v_limit
    or (select count(distinct ranking) from public.draw_game_results where ranking between 1 and v_limit)<>v_limit
    or (select count(*) from public.participants)<>v_limit then raise exception '請先為所有人設定不重複的完整排名'; end if;
  -- Gift number identifies the participant who supplied that gift.
  delete from public.draw_gift_mapping;
  insert into public.draw_gift_mapping(participant_id,gift_number)
  select id,row_number() over(order by created_at,id)::integer from public.participants;
  -- Draw sequence is separate and follows the confirmed game ranking.
  delete from public.draw_sequence;
  insert into public.draw_sequence(participant_id,ranking)
  select participant_id,ranking from public.draw_game_results;
  delete from public.draw_pool;
  insert into public.draw_pool(gift_number)
  select generate_series(1,v_limit);
  update public.event_settings set ranking_confirmed=true,draw_started=true where id=true;
  return true;
end $$;

create or replace function public.draw_next(p_participant_id uuid)
returns json language plpgsql security definer set search_path=public as $$
declare
 v_limit int; v_rank int; v_next uuid; v_my_number int; v_partner uuid;
 v_candidate int; v_people uuid[]; v_gifts int[]; v_gift_name text;
begin
  perform pg_advisory_xact_lock(817265);
  select participant_limit into v_limit from public.event_settings where id=true and draw_started and not draw_finished;
  if v_limit is null then raise exception '目前尚未開放抽籤'; end if;
  select ranking into v_rank from public.draw_game_results where participant_id=p_participant_id;
  if v_rank is null then raise exception '找不到你的抽籤順位'; end if;
  if exists(select 1 from public.draw_results where participant_id=p_participant_id) then
    raise exception '你已完成抽籤';
  end if;
  select s.participant_id into v_next from public.draw_sequence s
  where not exists(select 1 from public.draw_results d where d.participant_id=s.participant_id)
  order by s.ranking limit 1;
  if v_next is distinct from p_participant_id then raise exception '尚未輪到你抽籤'; end if;
  select gift_number into v_my_number from public.draw_gift_mapping where participant_id=p_participant_id;
  select case when c.participant_a=p_participant_id then c.participant_b else c.participant_a end into v_partner
  from public.draw_couples c where p_participant_id in(c.participant_a,c.participant_b) limit 1;
  select array_agg(gift_number order by gift_number) into v_gifts from public.draw_pool;
  select array_agg(id) into v_people from public.participants p
  where not exists(select 1 from public.draw_results d where d.participant_id=p.id)
    and p.id<>p_participant_id;
  foreach v_candidate in array coalesce(v_gifts,'{}'::integer[]) loop
    if v_candidate<>v_my_number and (v_partner is null or v_candidate<>(select gift_number from public.draw_gift_mapping where participant_id=v_partner)) then
      if public.draw_can_complete(array_remove(v_people,p_participant_id),array_remove(v_gifts,v_candidate)) then
        select p.submitted_gift into v_gift_name from public.draw_gift_mapping m join public.participants p on p.id=m.participant_id where m.gift_number=v_candidate;
        insert into public.draw_results(participant_id,gift_number) values(p_participant_id,v_candidate);
        delete from public.draw_pool where gift_number=v_candidate;
        if not exists(select 1 from public.draw_pool) then update public.event_settings set draw_finished=true where id=true; end if;
        return json_build_object('gift_number',v_candidate,'gift_name',v_gift_name);
      end if;
    end if;
  end loop;
  raise exception '找不到可維持完整合法配對的籤號，已停止抽籤';
end $$;



create or replace function public.public_draw_phase()
returns json language sql security definer set search_path=public as $$
 select json_build_object(
  'game_started',game_started,'game_closed',game_closed,'ranking_confirmed',ranking_confirmed,
  'draw_started',draw_started,'draw_finished',draw_finished,'voting_open',voting_open,
  'seconds_left',case when game_deadline is null then 0 else greatest(0,ceil(extract(epoch from (game_deadline-now())))::integer) end
 ) from public.event_settings where id=true;
$$;

create or replace function public.my_draw_status(p_participant_id uuid)
returns json language plpgsql security definer set search_path=public as $$
declare v_rank integer; v_current integer; v_done boolean;
begin
 select ranking into v_rank from public.draw_game_results where participant_id=p_participant_id;
 select ranking into v_current from public.draw_game_results g
 where not exists(select 1 from public.draw_results d where d.participant_id=g.participant_id)
 order by ranking limit 1;
 select draw_finished into v_done from public.event_settings where id=true;
 return json_build_object(
   'can_draw',coalesce(v_rank=v_current,false) and not exists(select 1 from public.draw_results where participant_id=p_participant_id),
   'my_rank',v_rank,'current_rank',v_current,'draw_finished',coalesce(v_done,false));
end $$;

create or replace function public.admin_open_voting(p_password text)
returns boolean language plpgsql security definer set search_path=public as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.event_settings where id=true and draw_finished) then raise exception '所有人尚未完成抽籤'; end if;
  update public.event_settings set voting_open=true where id=true;
  return true;
end $$;

revoke all on function public.draw_can_complete(uuid[],integer[]),public.enforce_unique_draw_couple_member() from public;
revoke all on public.draw_sequence from anon,authenticated;
revoke all on function public.draw_number(text,uuid,text),public.admin_set_couples(text,jsonb),public.admin_list_couples(text),public.admin_start_game(text),public.submit_game_click(uuid),public.admin_close_game(text),public.admin_ranking(text),public.admin_set_ranking(text,uuid,integer),public.admin_confirm_ranking(text),public.draw_next(uuid),public.admin_open_voting(text),public.my_draw_status(uuid),public.public_draw_phase() from public;
grant execute on function public.draw_number(text,uuid,text),public.admin_set_couples(text,jsonb),public.admin_list_couples(text),public.admin_start_game(text),public.submit_game_click(uuid),public.admin_close_game(text),public.admin_ranking(text),public.admin_set_ranking(text,uuid,integer),public.admin_confirm_ranking(text),public.draw_next(uuid),public.admin_open_voting(text),public.my_draw_status(uuid),public.public_draw_phase() to anon,authenticated;

commit;
