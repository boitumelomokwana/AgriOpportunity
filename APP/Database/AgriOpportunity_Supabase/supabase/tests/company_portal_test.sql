-- =====================================================================
-- company_portal_test.sql
-- Security / workflow test for migration 015 (company portal).
--
-- Covers the applicant privacy boundary:
--   * owner of the company sees their own applicant's contact fields;
--   * manager of an approved company sees the same permitted fields;
--   * plain member gets status/title/timestamps only;
--   * Company A cannot reach Company B's applicants;
--   * unauthenticated callers are rejected;
--   * a student who only marked "interested" (no real application) is hidden;
--   * a student with no application is never returned;
--   * a student cannot read another student's profile or applications.
--
-- Everything runs in a transaction and is rolled back, so it is safe to
-- run repeatedly against a local Supabase/Postgres harness after the
-- migrations have been applied. It is NOT run automatically here.
-- =====================================================================
\set ON_ERROR_STOP on
begin;

-- ---------------------------------------------------------------------
-- Fixed fixtures
-- ---------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data) values
  ('11111111-1111-4111-8111-111111111111', 'owner.a@test.local',      '{"full_name":"Owner A"}'),
  ('22222222-2222-4222-8222-222222222222', 'manager.a@test.local',    '{"full_name":"Manager A"}'),
  ('33333333-3333-4333-8333-333333333333', 'member.a@test.local',     '{"full_name":"Member A"}'),
  ('44444444-4444-4444-8444-444444444444', 'owner.b@test.local',      '{"full_name":"Owner B"}'),
  ('55555555-5555-4555-8555-555555555555', 'applicant.a@test.local',  '{"full_name":"Applicant A"}'),
  ('66666666-6666-4666-8666-666666666666', 'applicant.b@test.local',  '{"full_name":"Applicant B"}'),
  ('77777777-7777-4777-8777-777777777777', 'interested.a@test.local', '{"full_name":"Interested A"}'),
  ('88888888-8888-4888-8888-888888888888', 'noapp.a@test.local',      '{"full_name":"No Application"}');

-- Give the applicants real contact details so a leak is observable.
update public.profiles
set email = 'applicant.a@test.local',
    phone = '+27820000001'
where id = '55555555-5555-4555-8555-555555555555';

update public.profiles
set email = 'applicant.b@test.local',
    phone = '+27820000002'
where id = '66666666-6666-4666-8666-666666666666';

update public.profiles
set email = 'interested.a@test.local',
    phone = '+27820000003'
where id = '77777777-7777-4777-8777-777777777777';

update public.profiles
set email = 'noapp.a@test.local',
    phone = '+27820000004'
where id = '88888888-8888-4888-8888-888888888888';

insert into public.organizations (id, name, status, created_by) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'Portal Company A', 'approved',
   '11111111-1111-4111-8111-111111111111'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'Portal Company B', 'approved',
   '44444444-4444-4444-8444-444444444444');

-- The organization insert trigger adds the creator as owner. Normalise the
-- role rows so the test explicitly covers owner / manager / member.
insert into public.organization_members (organization_id, user_id, role) values
  ('aaaaaaaa-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'owner'),
  ('aaaaaaaa-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222', 'manager'),
  ('aaaaaaaa-0000-4000-8000-000000000001', '33333333-3333-4333-8333-333333333333', 'member'),
  ('bbbbbbbb-0000-4000-8000-000000000002', '44444444-4444-4444-8444-444444444444', 'owner')
on conflict (organization_id, user_id) do update set role = excluded.role;

insert into public.opportunities (
  id, title, provider, category, province, qualification, closing_date,
  description, tags, sector, source_name, source_url, organization_id,
  status, published
) values
  (
    'a0000000-0000-4000-8000-000000000001',
    'Company A Agronomy Internship', 'Portal Company A', 'Internship',
    'Gauteng', 'Degree', current_date + 30,
    'A test internship owned by Company A for the applicant privacy tests.',
    array['agriculture', 'internship'], 'Agriculture', 'Portal Company A',
    'https://example.test/company-a', 'aaaaaaaa-0000-4000-8000-000000000001',
    'published', true
  ),
  (
    'b0000000-0000-4000-8000-000000000002',
    'Company B Livestock Learnership', 'Portal Company B', 'Learnership',
    'Free State', 'Grade 12', current_date + 30,
    'A test learnership owned by Company B for the applicant privacy tests.',
    array['livestock', 'learnership'], 'Agriculture', 'Portal Company B',
    'https://example.test/company-b', 'bbbbbbbb-0000-4000-8000-000000000002',
    'published', true
  );

insert into public.applications (user_id, opportunity_id, status, applied_at, notes) values
  ('55555555-5555-4555-8555-555555555555', 'a0000000-0000-4000-8000-000000000001',
   'applied', now(), 'Company A applicant note'),
  ('66666666-6666-4666-8666-666666666666', 'b0000000-0000-4000-8000-000000000002',
   'applied', now(), 'Company B applicant note'),
  -- Saved/tracking state only: must never be treated as an application.
  ('77777777-7777-4777-8777-777777777777', 'a0000000-0000-4000-8000-000000000001',
   'interested', null, null);

-- The broad profile policy must not exist after migration 015.
do $$
begin
  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'profiles'
      and policyname = 'profiles_select_applicants'
  ) then
    raise exception 'broad profiles_select_applicants policy still exists';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1. Company owner A sees their own applicant, with contact details
-- ---------------------------------------------------------------------
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
set local role authenticated;

do $$
declare
  r record;
  v_count int;
begin
  select count(*) into v_count
  from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001');
  if v_count <> 1 then
    raise exception 'owner A expected 1 applicant, got %', v_count;
  end if;

  select * into r
  from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001')
  where applicant_id = '55555555-5555-4555-8555-555555555555';

  if not found then
    raise exception 'owner A cannot see their own applicant';
  end if;
  if r.applicant_name is distinct from 'Applicant A' then
    raise exception 'owner A got wrong applicant name: %', r.applicant_name;
  end if;
  if r.applicant_email is distinct from 'applicant.a@test.local' then
    raise exception 'owner A got wrong applicant email: %', r.applicant_email;
  end if;
  if r.applicant_phone is distinct from '+27820000001' then
    raise exception 'owner A got wrong applicant phone: %', r.applicant_phone;
  end if;
  if r.opportunity_title is distinct from 'Company A Agronomy Internship' then
    raise exception 'owner A got wrong opportunity: %', r.opportunity_title;
  end if;
  if r.status is distinct from 'applied' then
    raise exception 'owner A got wrong status: %', r.status;
  end if;
  if r.notes is distinct from 'Company A applicant note' then
    raise exception 'owner A got wrong notes: %', r.notes;
  end if;

  -- The "interested" student was never returned.
  if exists (
    select 1 from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001')
    where applicant_id = '77777777-7777-4777-8777-777777777777'
  ) then
    raise exception 'owner A can see a student who only marked interested';
  end if;

  -- Company B's applicant was never returned.
  if exists (
    select 1 from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001')
    where applicant_id = '66666666-6666-4666-8666-666666666666'
  ) then
    raise exception 'owner A can see Company B applicant';
  end if;

  -- A user with no application row is never returned.
  if exists (
    select 1 from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001')
    where applicant_id = '88888888-8888-4888-8888-888888888888'
  ) then
    raise exception 'owner A can see a user who never applied';
  end if;
end $$;

-- Direct profile access is still closed even for a company owner.
do $$
begin
  if exists (
    select 1 from public.profiles
    where id = '55555555-5555-4555-8555-555555555555'
  ) then
    raise exception 'company owner can SELECT whole applicant profile rows';
  end if;
end $$;

reset role;

-- ---------------------------------------------------------------------
-- 2. Manager A sees the same permitted applicant fields
-- ---------------------------------------------------------------------
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
set local role authenticated;

do $$
declare
  r record;
begin
  select * into r
  from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001')
  where applicant_id = '55555555-5555-4555-8555-555555555555';

  if not found then
    raise exception 'manager A cannot see the company applicant';
  end if;
  if r.applicant_email is distinct from 'applicant.a@test.local'
     or r.applicant_phone is distinct from '+27820000001' then
    raise exception 'manager A did not receive permitted contact fields';
  end if;
end $$;

reset role;

-- ---------------------------------------------------------------------
-- 3. Plain member A gets only non-contact fields
-- ---------------------------------------------------------------------
set local request.jwt.claims =
  '{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}';
set local role authenticated;

do $$
declare
  r record;
  v_count int;
begin
  select count(*) into v_count
  from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001');
  if v_count <> 1 then
    raise exception 'member A expected 1 visible application, got %', v_count;
  end if;

  select * into r
  from public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001');

  if r.applicant_id is not null then
    raise exception 'member A received applicant user id';
  end if;
  if r.applicant_name is not null then
    raise exception 'member A received applicant name';
  end if;
  if r.applicant_email is not null then
    raise exception 'member A received applicant email';
  end if;
  if r.applicant_phone is not null then
    raise exception 'member A received applicant phone';
  end if;
  if r.notes is not null then
    raise exception 'member A received private applicant notes';
  end if;
  if r.status is distinct from 'applied' then
    raise exception 'member A cannot see application status';
  end if;
  if r.opportunity_title is distinct from 'Company A Agronomy Internship' then
    raise exception 'member A cannot see the opportunity title';
  end if;

  -- Member can read own-org applications, but not the "interested" row.
  if (select count(*) from public.applications
      where opportunity_id = 'a0000000-0000-4000-8000-000000000001') <> 1 then
    raise exception 'member A sees the wrong number of own-org applications';
  end if;

  -- Member cannot read any profile except their own.
  if exists (
    select 1 from public.profiles
    where id = '55555555-5555-4555-8555-555555555555'
  ) then
    raise exception 'member A can read the applicant profile row';
  end if;

  -- Member must not be able to change application status.
  begin
    perform public.company_set_application_status(
      (select id from public.applications
       where opportunity_id = 'a0000000-0000-4000-8000-000000000001'
       limit 1),
      'shortlisted',
      'member should not be able to do this');
    raise exception 'member A was able to change an application status';
  exception when insufficient_privilege then
    null; -- expected
  end;
end $$;

reset role;

-- ---------------------------------------------------------------------
-- 4. Company A cannot access Company B's applicants
-- ---------------------------------------------------------------------
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
set local role authenticated;

do $$
begin
  begin
    perform public.company_list_applicants('bbbbbbbb-0000-4000-8000-000000000002');
    raise exception 'owner A was able to call the RPC for Company B';
  exception when insufficient_privilege then
    null; -- expected
  end;

  -- The RLS policy must also hide Company B's application rows.
  if exists (
    select 1 from public.applications
    where opportunity_id = 'b0000000-0000-4000-8000-000000000002'
  ) then
    raise exception 'owner A can read Company B applications via RLS';
  end if;
end $$;

reset role;

-- ---------------------------------------------------------------------
-- 5. Unauthenticated callers are rejected
-- ---------------------------------------------------------------------
set local request.jwt.claims = '{"role":"authenticated"}';
set local role authenticated;

do $$
begin
  begin
    perform public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001');
    raise exception 'unauthenticated caller reached the applicant RPC';
  exception when insufficient_privilege then
    null; -- expected
  end;
end $$;

reset role;

-- anon and service_role must not hold EXECUTE on the client RPC.
do $$
begin
  if has_function_privilege(
       'anon',
       'public.company_list_applicants(uuid)',
       'execute'
     ) then
    raise exception 'anon has EXECUTE on company_list_applicants';
  end if;

  if has_function_privilege(
       'service_role',
       'public.company_list_applicants(uuid)',
       'execute'
     ) then
    raise exception 'service_role has EXECUTE on company_list_applicants';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 6. Student cannot read another student's private data
-- ---------------------------------------------------------------------
set local request.jwt.claims =
  '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}';
set local role authenticated;

do $$
begin
  if (select count(*) from public.profiles
      where id = '55555555-5555-4555-8555-555555555555') <> 1 then
    raise exception 'student cannot read their own profile';
  end if;

  if exists (
    select 1 from public.profiles
    where id = '66666666-6666-4666-8666-666666666666'
  ) then
    raise exception 'student can read another student profile';
  end if;

  if exists (
    select 1 from public.applications
    where user_id = '66666666-6666-4666-8666-666666666666'
  ) then
    raise exception 'student can read another student application';
  end if;

  begin
    perform public.company_list_applicants('aaaaaaaa-0000-4000-8000-000000000001');
    raise exception 'student was able to call a company applicant RPC';
  exception when insufficient_privilege then
    null; -- expected
  end;
end $$;

reset role;

rollback;
