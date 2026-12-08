-- Maskan CRM database setup for a NEW, empty Supabase project.
-- Run once: Supabase dashboard > SQL Editor > New query > paste > Run.
-- (Already applied to the "Maskan" project.)

create table public.re_orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  invite_code text not null unique default substr(md5(random()::text||clock_timestamp()::text),1,8),
  form_key text not null unique default substr(md5(random()::text||clock_timestamp()::text||'f'),1,16),
  created_at timestamptz default now()
);
create table public.re_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  org_id uuid not null references public.re_orgs(id) on delete cascade,
  role text not null check (role in ('owner','agent')),
  name text not null,
  created_at timestamptz default now()
);
create index re_members_org_idx on public.re_members(org_id);
create table public.re_records (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.re_orgs(id) on delete cascade,
  kind text not null,
  assignee uuid,
  data jsonb not null default '{}',
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index re_records_org_kind_idx on public.re_records(org_id, kind);
create index re_records_assignee_idx on public.re_records(assignee);

create or replace function public.re_my_org() returns uuid language sql stable security definer set search_path=public as $$ select org_id from public.re_members where user_id=auth.uid() limit 1 $$;
create or replace function public.re_my_role() returns text language sql stable security definer set search_path=public as $$ select role from public.re_members where user_id=auth.uid() limit 1 $$;

create or replace function public.re_create_org(p_org text, p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if exists(select 1 from public.re_members where user_id=auth.uid()) then raise exception 'You already belong to an agency'; end if;
  if length(trim(coalesce(p_org,'')))<2 then raise exception 'Enter an agency name'; end if;
  insert into public.re_orgs(name) values (left(trim(p_org),80)) returning id into v;
  insert into public.re_members(user_id,org_id,role,name) values (auth.uid(),v,'owner',left(trim(coalesce(nullif(p_name,''),'Owner')),60));
  return v;
end $$;

create or replace function public.re_join_org(p_code text, p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if exists(select 1 from public.re_members where user_id=auth.uid()) then raise exception 'You already belong to an agency'; end if;
  select id into v from public.re_orgs where invite_code=lower(trim(coalesce(p_code,'')));
  if v is null then raise exception 'That invite code was not found'; end if;
  insert into public.re_members(user_id,org_id,role,name) values (auth.uid(),v,'agent',left(trim(coalesce(nullif(p_name,''),'Agent')),60));
  return v;
end $$;

create or replace function public.re_regen_invite() returns text language plpgsql security definer set search_path=public as $$
declare c text;
begin
  if public.re_my_role() is distinct from 'owner' then raise exception 'Only the owner can do this'; end if;
  c:=substr(md5(random()::text||clock_timestamp()::text),1,8);
  update public.re_orgs set invite_code=c where id=public.re_my_org();
  return c;
end $$;

create or replace function public.re_public_lead(p_key text, p_name text, p_phone text, p_budget numeric default null, p_area text default null, p_type text default null, p_msg text default null) returns text language plpgsql security definer set search_path=public as $$
declare o uuid; digits text; ex uuid; ag uuid; agname text; rid uuid;
begin
  select id into o from public.re_orgs where form_key=p_key;
  if o is null then raise exception 'Invalid form'; end if;
  p_name:=left(trim(coalesce(p_name,'')),80); p_phone:=left(trim(coalesce(p_phone,'')),30);
  digits:=regexp_replace(p_phone,'\D','','g');
  if length(p_name)<2 or length(digits)<7 then raise exception 'Name and phone are required'; end if;
  if (select count(*) from public.re_records where org_id=o and kind='lead' and data->>'source'='Website form' and (data->>'created')::timestamptz > now()-interval '1 hour')>60 then raise exception 'Too many submissions, please try later'; end if;
  select id into ex from public.re_records where org_id=o and kind='lead' and regexp_replace(coalesce(data->>'phone',''),'\D','','g')=digits limit 1;
  if ex is not null then
    insert into public.re_records(org_id,kind,assignee,data)
      select o,'activity',assignee,jsonb_build_object('lead',ex::text,'type','note','text','Submitted the website form again. '||left(coalesce(p_msg,''),300),'at',now(),'by','Website form') from public.re_records where id=ex;
    return 'exists';
  end if;
  select m.user_id,m.name into ag,agname from public.re_members m where m.org_id=o
    order by (m.role='agent') desc, (select count(*) from public.re_records r where r.org_id=o and r.kind='lead' and r.assignee=m.user_id) asc, m.created_at limit 1;
  rid:=gen_random_uuid();
  insert into public.re_records(id,org_id,kind,assignee,data) values (rid,o,'lead',ag,jsonb_build_object('name',p_name,'phone',p_phone,'source','Website form','budget',coalesce(p_budget,0),'area',left(coalesce(p_area,''),80),'type',case when p_type in ('Plot','House','Flat','Shop','Commercial') then p_type else '' end,'stage','New','follow',to_char(current_date,'YYYY-MM-DD'),'notes',left(coalesce(p_msg,''),500),'created',now(),'agent',coalesce(agname,'')));
  insert into public.re_records(org_id,kind,assignee,data) values (o,'activity',ag,jsonb_build_object('lead',rid::text,'type','note','text','Lead arrived from the website form.','at',now(),'by','Website form'));
  return 'ok';
end $$;

revoke execute on function public.re_my_org(), public.re_my_role(), public.re_create_org(text,text), public.re_join_org(text,text), public.re_regen_invite() from public, anon;
grant execute on function public.re_my_org(), public.re_my_role(), public.re_create_org(text,text), public.re_join_org(text,text), public.re_regen_invite() to authenticated;
grant execute on function public.re_public_lead(text,text,text,numeric,text,text,text) to anon, authenticated;

alter table public.re_orgs enable row level security;
alter table public.re_members enable row level security;
alter table public.re_records enable row level security;
create policy re_org_sel on public.re_orgs for select to authenticated using (id = public.re_my_org());
create policy re_org_upd on public.re_orgs for update to authenticated using (id = public.re_my_org() and public.re_my_role()='owner') with check (id = public.re_my_org());
create policy re_mem_sel on public.re_members for select to authenticated using (org_id = public.re_my_org());
create policy re_mem_upd on public.re_members for update to authenticated using (org_id = public.re_my_org() and public.re_my_role()='owner') with check (org_id = public.re_my_org());
create policy re_mem_del on public.re_members for delete to authenticated using (org_id = public.re_my_org() and public.re_my_role()='owner' and user_id <> auth.uid());
create policy re_rec_sel on public.re_records for select to authenticated using (org_id = public.re_my_org() and (public.re_my_role()='owner' or assignee is null or assignee = auth.uid()));
create policy re_rec_ins on public.re_records for insert to authenticated with check (org_id = public.re_my_org() and (public.re_my_role()='owner' or (assignee is null or assignee = auth.uid())));
create policy re_rec_upd on public.re_records for update to authenticated using (org_id = public.re_my_org() and (public.re_my_role()='owner' or assignee is null or assignee = auth.uid())) with check (org_id = public.re_my_org() and (public.re_my_role()='owner' or assignee is null or assignee = auth.uid()));
create policy re_rec_del on public.re_records for delete to authenticated using (org_id = public.re_my_org() and (public.re_my_role()='owner' or (assignee = auth.uid() and kind='activity')));

-- Table access for logged-in users (row security above decides which rows they can see)
grant select, update on public.re_orgs to authenticated;
grant select, update, delete on public.re_members to authenticated;
grant select, insert, update, delete on public.re_records to authenticated;

-- ===== Part 2: payment proofs, live updates, owner-only agency settings =====
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('re-proofs','re-proofs',false,5242880,array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;
create policy re_proof_sel on storage.objects for select to authenticated using (bucket_id='re-proofs' and (storage.foldername(name))[1]=public.re_my_org()::text and (public.re_my_role()='owner' or (storage.foldername(name))[2]=auth.uid()::text));
create policy re_proof_ins on storage.objects for insert to authenticated with check (bucket_id='re-proofs' and (storage.foldername(name))[1]=public.re_my_org()::text and (storage.foldername(name))[2]=auth.uid()::text);
create policy re_proof_del on storage.objects for delete to authenticated using (bucket_id='re-proofs' and (storage.foldername(name))[1]=public.re_my_org()::text and (public.re_my_role()='owner' or (storage.foldername(name))[2]=auth.uid()::text));

alter publication supabase_realtime add table public.re_records;

drop policy re_rec_ins on public.re_records;
drop policy re_rec_upd on public.re_records;
drop policy re_rec_del on public.re_records;
create policy re_rec_ins on public.re_records for insert to authenticated with check (org_id = public.re_my_org() and (public.re_my_role()='owner' or (kind<>'cfg' and (assignee is null or assignee = auth.uid()))));
create policy re_rec_upd on public.re_records for update to authenticated using (org_id = public.re_my_org() and (public.re_my_role()='owner' or assignee is null or assignee = auth.uid())) with check (org_id = public.re_my_org() and (public.re_my_role()='owner' or (kind<>'cfg' and (assignee is null or assignee = auth.uid()))));
create policy re_rec_del on public.re_records for delete to authenticated using (org_id = public.re_my_org() and (public.re_my_role()='owner' or (assignee = auth.uid() and kind='activity')));
