-- Isolated test harness: 13 virtual people + 1 real mobile test slot.
-- Does not read, update, or delete real participants, couples, draw results, or gifts.
begin;

create table if not exists public.draw_test_people (
  id uuid primary key,
  display_name text not null,
  submitted_gift text not null,
  click_count integer not null default 0,
  ranking integer unique,
  gift_number integer not null unique,
  client_id uuid unique
);
create table if not exists public.draw_test_pairs (
  participant_a uuid not null references public.draw_test_people(id) on delete cascade,
  participant_b uuid not null references public.draw_test_people(id) on delete cascade,
  primary key(participant_a,participant_b),
  check(participant_a<>participant_b)
);
create table if not exists public.draw_test_draws (
  participant_id uuid primary key references public.draw_test_people(id) on delete cascade,
  gift_number integer not null unique,
  gift_owner_id uuid not null references public.draw_test_people(id)
);
create table if not exists public.draw_test_state (
  singleton boolean primary key default true check(singleton),
  started boolean not null default false,
  game_started boolean not null default false,
  completed boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.draw_test_state add column if not exists game_started boolean not null default false;
alter table public.draw_test_people add column if not exists client_id uuid;
alter table public.draw_test_people alter column ranking drop not null;
create unique index if not exists draw_test_people_client_id_uidx on public.draw_test_people(client_id) where client_id is not null;
insert into public.draw_test_state(singleton) values(true) on conflict(singleton) do nothing;

create or replace function public.draw_test_can_complete(p_people uuid[],p_gifts integer[])
returns boolean language plpgsql security definer set search_path=public as $$
declare
  v_person uuid;
  v_partner uuid;
  v_gift integer;
begin
  if coalesce(array_length(p_people,1),0)=0 then return true; end if;
  if coalesce(array_length(p_people,1),0)<>coalesce(array_length(p_gifts,1),0) then return false; end if;

  select x.id into v_person
  from unnest(p_people) x(id)
  order by (
    select count(*) from unnest(p_gifts) g(n)
    where g.n<>(select gift_number from public.draw_test_people where id=x.id)
      and not exists(
        select 1 from public.draw_test_pairs c
        join public.draw_test_people partner
          on partner.id=case when c.participant_a=x.id then c.participant_b else c.participant_a end
        where x.id in(c.participant_a,c.participant_b)
          and partner.gift_number=g.n
      )
  ) asc
  limit 1;

  select case when c.participant_a=v_person then c.participant_b else c.participant_a end
  into v_partner from public.draw_test_pairs c
  where v_person in(c.participant_a,c.participant_b) limit 1;

  foreach v_gift in array p_gifts loop
    if v_gift<>(select gift_number from public.draw_test_people where id=v_person)
      and (v_partner is null or v_gift<>(select gift_number from public.draw_test_people where id=v_partner)) then
      if public.draw_test_can_complete(
        array_remove(p_people,v_person),
        array_remove(p_gifts,v_gift)
      ) then return true; end if;
    end if;
  end loop;
  return false;
end $$;

drop function if exists public.admin_test_start(text);
create function public.admin_test_start(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare i integer; v_id uuid;
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  delete from public.draw_test_draws where true;
  delete from public.draw_test_pairs where true;
  delete from public.draw_test_people where true;
  for i in 1..13 loop
    v_id:=('00000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid;
    insert into public.draw_test_people(id,display_name,submitted_gift,click_count,ranking,gift_number)
    values(v_id,'測試者 '||lpad(i::text,2,'0'),'虛擬禮物 '||lpad(i::text,2,'0'),0,null,i);
  end loop;
  -- Gift slot 14 is reserved for one real phone joining through #test.
  insert into public.draw_test_people(id,display_name,submitted_gift,click_count,ranking,gift_number,client_id)
  values('00000000-0000-4000-8000-000000000014'::uuid,'手機測試名額（待加入）','待手機填寫',0,null,14,null);
  -- Start with no couples so the administrator can choose any A/B pair.
  update public.draw_test_state set started=true,game_started=false,completed=false,created_at=now() where singleton=true;
  return true;
end $$;


-- Separate virtual-couple management; never touches production draw_couples.
drop function if exists public.admin_test_set_couples(text,jsonb);
create function public.admin_test_set_couples(p_password text,p_pairs jsonb)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare
  v_pair jsonb;
  v_a uuid;
  v_b uuid;
  v_used uuid[] := array[]::uuid[];
  v_count integer := 0;
begin
  if not coalesce(public.admin_check(p_password),false) then
    raise exception '管理員密碼錯誤';
  end if;
  if exists(select 1 from public.draw_test_draws) then
    raise exception '虛擬抽籤已執行，請先 Reset 後再修改配對';
  end if;
  if jsonb_typeof(coalesce(p_pairs,'[]'::jsonb)) <> 'array' then
    raise exception '配對資料格式錯誤';
  end if;
  if jsonb_array_length(coalesce(p_pairs,'[]'::jsonb)) > 7 then
    raise exception '最多只能設定 7 對';
  end if;

  delete from public.draw_test_pairs where participant_a is not null;
  for v_pair in select value from jsonb_array_elements(coalesce(p_pairs,'[]'::jsonb))
  loop
    v_a := (v_pair->>'participant_a')::uuid;
    v_b := (v_pair->>'participant_b')::uuid;
    if v_a = v_b then raise exception '不可配對同一位虛擬參加者'; end if;
    if not exists(select 1 from public.draw_test_people where id=v_a)
       or not exists(select 1 from public.draw_test_people where id=v_b) then
      raise exception '配對名單包含不存在的虛擬參加者';
    end if;
    if v_a = any(v_used) or v_b = any(v_used) then
      raise exception '同一位虛擬參加者不可重複配對';
    end if;
    v_used := array_append(v_used,v_a);
    v_used := array_append(v_used,v_b);
    insert into public.draw_test_pairs(participant_a,participant_b) values(v_a,v_b);
    v_count := v_count + 1;
  end loop;
  return true;
end $$;

drop function if exists public.admin_test_list_couples(text);
create function public.admin_test_list_couples(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then
    raise exception '管理員密碼錯誤';
  end if;
  return coalesce((select json_agg(json_build_object(
    'participant_a',c.participant_a,
    'participant_b',c.participant_b
  )) from public.draw_test_pairs c),'[]'::json);
end $$;


drop function if exists public.admin_test_begin_game(text);
create function public.admin_test_begin_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.draw_test_people where client_id is not null) then raise exception '請先讓手機加入測試名額，再開始小遊戲'; end if;
  if (select count(*) from public.draw_test_people)<>14 then raise exception '測試名額資料不完整'; end if;
  if exists(select 1 from public.draw_test_draws) then raise exception '已執行抽籤，請先 Reset'; end if;
  update public.draw_test_people set click_count=0,ranking=null;
  update public.draw_test_state set game_started=true,completed=false where singleton=true;
  return true;
end $$;

drop function if exists public.admin_test_close_game(text);
create function public.admin_test_close_game(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.draw_test_state where singleton=true and game_started=true) then raise exception '虛擬小遊戲尚未開始'; end if;
  with ranked as (
    select id,row_number() over(order by click_count desc,id) as rn
    from public.draw_test_people
  )
  update public.draw_test_people p set ranking=r.rn from ranked r where p.id=r.id;
  update public.draw_test_state set game_started=false where singleton=true;
  return true;
end $$;

drop function if exists public.admin_test_snapshot(text);
create function public.admin_test_snapshot(p_password text)
returns json language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  return json_build_object(
    'participants',(select coalesce(json_agg(json_build_object(
      'id',p.id,'client_id',p.client_id,'is_mobile',p.client_id is not null,'display_name',p.display_name,'submitted_gift',p.submitted_gift,
      'click_count',p.click_count,'ranking',p.ranking,
      'gift_number',p.gift_number,
      'drawn_gift_number',(select d.gift_number from public.draw_test_draws d where d.participant_id=p.id)
    ) order by p.ranking),'[]'::json) from public.draw_test_people p),
    'couples',(select coalesce(json_agg(json_build_object('participant_a',participant_a,'participant_b',participant_b)),'[]'::json) from public.draw_test_pairs),
    'draw_count',(select count(*) from public.draw_test_draws),
    'completed',(select completed from public.draw_test_state where singleton=true),
    'game_started',(select game_started from public.draw_test_state where singleton=true)
  );
end $$;

drop function if exists public.admin_test_set_clicks(text,uuid,integer);
create function public.admin_test_set_clicks(p_password text,p_participant_id uuid,p_click_count integer)
returns boolean language plpgsql security definer set search_path=public as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.draw_test_state where singleton=true and game_started=true) then raise exception '請先開始虛擬小遊戲'; end if;
  if p_click_count<0 then raise exception '點擊次數不可小於 0'; end if;
  update public.draw_test_people set click_count=p_click_count where id=p_participant_id;
  if not found then raise exception '找不到虛擬測試者'; end if;
  return true;
end $$;

drop function if exists public.admin_reset_test_mode(text);
create function public.admin_reset_test_mode(p_password text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
begin
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  delete from public.draw_test_draws where true;
  delete from public.draw_test_pairs where true;
  delete from public.draw_test_people where true;
  update public.draw_test_state set started=false,game_started=false,completed=false where singleton=true;
  return true;
end $$;

drop function if exists public.admin_test_run_draw(text);
create function public.admin_test_run_draw(p_password text)
returns json language plpgsql security definer set search_path=public as $$
declare
  v_people uuid[];
  v_gifts integer[];
  v_person uuid;
  v_partner uuid;
  v_gift integer;
  v_owner uuid;
  v_results json;
  v_bad integer;
begin
  perform pg_advisory_xact_lock(817269);
  if not coalesce(public.admin_check(p_password),false) then raise exception '管理員密碼錯誤'; end if;
  if not exists(select 1 from public.draw_test_state where singleton=true and started and not game_started) then raise exception '請先建立虛擬測試者並結束虛擬小遊戲'; end if;
  if exists(select 1 from public.draw_test_people where client_id is null) then raise exception '手機尚未加入測試名額'; end if;
  if exists(select 1 from public.draw_test_people where ranking is null) then raise exception '請先結束虛擬小遊戲並產生排名'; end if;
  delete from public.draw_test_draws where true;

  for v_person in select id from public.draw_test_people order by ranking loop
    if exists(select 1 from public.draw_test_draws where participant_id=v_person) then continue; end if;
    select array_agg(p.id order by p.ranking) into v_people
      from public.draw_test_people p
      where not exists(select 1 from public.draw_test_draws d where d.participant_id=p.id);
    select array_agg(gift_number order by gift_number) into v_gifts
      from public.draw_test_people p
      where not exists(select 1 from public.draw_test_draws d where d.gift_number=p.gift_number);
    select case when c.participant_a=v_person then c.participant_b else c.participant_a end
      into v_partner from public.draw_test_pairs c
      where v_person in(c.participant_a,c.participant_b) limit 1;

    v_gift:=null;
    foreach v_gift in array v_gifts loop
      if v_gift<>(select gift_number from public.draw_test_people where id=v_person)
        and (v_partner is null or v_gift<>(select gift_number from public.draw_test_people where id=v_partner)) then
        select id into v_owner from public.draw_test_people where gift_number=v_gift;
        if public.draw_test_can_complete(
          array_remove(v_people,v_person),
          array_remove(v_gifts,v_gift)
        ) then
          insert into public.draw_test_draws(participant_id,gift_number,gift_owner_id)
          values(v_person,v_gift,v_owner);
          exit;
        end if;
      end if;
    end loop;
    if not exists(select 1 from public.draw_test_draws where participant_id=v_person) then
      raise exception '虛擬測試失敗：% 找不到合法禮物',v_person;
    end if;
  end loop;

  select count(*) into v_bad
  from public.draw_test_draws d
  join public.draw_test_people p on p.id=d.participant_id
  where d.gift_owner_id=d.participant_id
     or exists(
       select 1 from public.draw_test_pairs c
       where (c.participant_a=d.participant_id and c.participant_b=d.gift_owner_id)
          or (c.participant_b=d.participant_id and c.participant_a=d.gift_owner_id)
     );
  if v_bad>0 then raise exception '虛擬測試失敗：抽到本人或伴侶禮物'; end if;
  if (select count(*) from public.draw_test_draws)<>14
     or (select count(distinct gift_number) from public.draw_test_draws)<>14 then
    raise exception '虛擬測試失敗：抽籤數量或唯一性不符';
  end if;
  update public.draw_test_state set completed=true where singleton=true;
  select json_agg(json_build_object(
    'participant',(select display_name from public.draw_test_people where id=d.participant_id),
    'gift_owner',(select display_name from public.draw_test_people where id=d.gift_owner_id),
    'gift_number',d.gift_number
  ) order by (select ranking from public.draw_test_people where id=d.participant_id))
  into v_results from public.draw_test_draws d;
  return json_build_object('success',true,'draw_count',14,'unique_gifts',14,'invalid_self_or_partner',v_bad,'results',v_results);
end $$;


-- One-phone test registration. The phone claims only the reserved gift slot 14.
drop function if exists public.test_mobile_register(uuid,text,text);
create function public.test_mobile_register(p_client_id uuid,p_name text,p_gift text)
returns json
language plpgsql
security definer
set search_path=public
as $$
declare v_row public.draw_test_people;
begin
  if p_client_id is null then raise exception '手機識別碼無效'; end if;
  if length(trim(coalesce(p_name,'')))=0 or length(trim(coalesce(p_gift,'')))=0 then
    raise exception '姓名與禮物名稱不可空白';
  end if;
  perform pg_advisory_xact_lock(817270);
  select * into v_row from public.draw_test_people where client_id=p_client_id;
  if found then
    return json_build_object('success',true,'display_name',v_row.display_name,'submitted_gift',v_row.submitted_gift);
  end if;
  update public.draw_test_people
  set client_id=p_client_id,display_name=trim(p_name),submitted_gift=trim(p_gift)
  where gift_number=14 and client_id is null;
  if not found then raise exception '手機測試名額已被使用，請由管理員重置測試模式'; end if;
  return json_build_object('success',true,'display_name',trim(p_name),'submitted_gift',trim(p_gift));
end $$;

drop function if exists public.test_mobile_click(uuid);
create function public.test_mobile_click(p_client_id uuid)
returns integer
language plpgsql
security definer
set search_path=public
as $$
declare v_count integer;
begin
  if not exists(select 1 from public.draw_test_state where singleton=true and started and game_started) then
    raise exception '手機測試小遊戲尚未開始或已結束';
  end if;
  update public.draw_test_people
  set click_count=click_count+1
  where client_id=p_client_id and gift_number=14
  returning click_count into v_count;
  if not found then raise exception '找不到此手機的測試登記'; end if;
  return v_count;
end $$;

drop function if exists public.test_mobile_status(uuid);
create function public.test_mobile_status(p_client_id uuid)
returns json
language plpgsql
security definer
set search_path=public
as $$
begin
  return json_build_object(
    'registered',exists(select 1 from public.draw_test_people where client_id=p_client_id and gift_number=14),
    'participant',(select json_build_object(
      'display_name',p.display_name,
      'submitted_gift',p.submitted_gift,
      'click_count',p.click_count,
      'ranking',p.ranking,
      'drawn_gift_number',(select d.gift_number from public.draw_test_draws d where d.participant_id=p.id)
    ) from public.draw_test_people p where p.client_id=p_client_id and p.gift_number=14),
    'game_started',(select game_started from public.draw_test_state where singleton=true),
    'started',(select started from public.draw_test_state where singleton=true),
    'completed',(select completed from public.draw_test_state where singleton=true)
  );
end $$;

-- Enforce row-level security; browser roles have no direct table policies.
alter table public.draw_test_people enable row level security;
alter table public.draw_test_pairs enable row level security;
alter table public.draw_test_draws enable row level security;
alter table public.draw_test_state enable row level security;

revoke all on public.draw_test_people,public.draw_test_pairs,public.draw_test_draws,public.draw_test_state from anon,authenticated;
revoke all on function public.draw_test_can_complete(uuid[],integer[]) from public,anon,authenticated;
revoke all on function public.test_mobile_register(uuid,text,text),public.test_mobile_click(uuid),public.test_mobile_status(uuid) from public;
revoke all on function public.admin_test_start(text),public.admin_test_snapshot(text),public.admin_test_set_clicks(text,uuid,integer),public.admin_reset_test_mode(text),public.admin_test_run_draw(text),public.admin_test_set_couples(text,jsonb),public.admin_test_list_couples(text),public.admin_test_begin_game(text),public.admin_test_close_game(text) from public;
grant execute on function public.admin_test_start(text),public.admin_test_snapshot(text),public.admin_test_set_clicks(text,uuid,integer),public.admin_reset_test_mode(text),public.admin_test_run_draw(text),public.admin_test_set_couples(text,jsonb),public.admin_test_list_couples(text),public.admin_test_begin_game(text),public.admin_test_close_game(text),public.test_mobile_register(uuid,text,text),public.test_mobile_click(uuid),public.test_mobile_status(uuid) to anon,authenticated;

commit;
