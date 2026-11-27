-- 016_license_governance.sql
-- Licensing-aware source governance for the discovery subsystem.
--
-- Additive only: no tables, columns, RLS policies or grants are changed. This
-- migration rewrites two existing SECURITY DEFINER functions so the licence
-- rules enforced by the backend API (src/discovery/license.js) also hold at
-- the database level. Licence metadata is stored in
-- discovery_sources.config->'license' (JSONB), introduced by the backend in
-- Phase 1A:
--
--   {
--     "license_class": "open" | "permission_required" | "non_commercial_only"
--                    | "restricted" | "unknown",
--     "commercial_approved": boolean,
--     "attribution_required": boolean,
--     "attribution_text": text,
--     "allowed_usage": text,
--     "content_storage": text,
--     "permission_reference": text,
--     "last_license_review": "YYYY-MM-DD"
--   }
--
-- Rules enforced here (mirroring BACKEND/src/discovery/license.js):
--   * license_class must be one of the five supported classes.
--   * restricted/unknown sources can never be enabled.
--   * permission_required sources need config.license.permission_reference.
--   * non_commercial_only sources cannot be commercially approved without a
--     documented review (permission_reference + last_license_review).
--   * unknown/restricted sources can never be commercially approved.
--
-- Do not apply until reviewed together with the Phase 1A backend code.

-- ---------------------------------------------------------------------
-- Shared helper: reasons why a source licence blocks enabling
-- ---------------------------------------------------------------------
create or replace function public.discovery_license_blockers(p_config jsonb)
returns text[]
language plpgsql
stable
set search_path = public
as $$
declare
  v_license jsonb;
  v_class text;
  v_blockers text[] := '{}';
begin
  v_license := coalesce(p_config -> 'license', '{}'::jsonb);
  v_class := coalesce(
    nullif(trim(v_license ->> 'license_class'), ''),
    'unknown'
  );

  if v_class not in ('open', 'permission_required', 'non_commercial_only',
                     'restricted', 'unknown') then
    v_blockers := array_append(v_blockers,
      'license.license_class is not a supported classification');
    return v_blockers;
  end if;

  if v_class = 'restricted' then
    v_blockers := array_append(v_blockers,
      'This source is classified as restricted; collection is not allowed');
  elsif v_class = 'unknown' then
    v_blockers := array_append(v_blockers,
      'This source has not been licence-classified yet (unknown)');
  elsif v_class = 'permission_required'
        and coalesce(trim(v_license ->> 'permission_reference'), '') = '' then
    v_blockers := array_append(v_blockers,
      'Permission-required sources need a documented permission reference before enabling');
  end if;

  if coalesce((v_license ->> 'commercial_approved')::boolean, false) then
    if v_class = 'non_commercial_only'
       and (coalesce(trim(v_license ->> 'permission_reference'), '') = ''
            or coalesce(trim(v_license ->> 'last_license_review'), '') = '') then
      v_blockers := array_append(v_blockers,
        'Marking a non-commercial-only source as commercially approved requires ' ||
        'a documented licence review (permission_reference and last_license_review)');
    end if;
    if v_class in ('unknown', 'restricted') then
      v_blockers := array_append(
        v_blockers,
        format('Commercial use cannot be approved while the licence is %s', v_class));
    end if;
  end if;

  return v_blockers;
end;
$$;

comment on function public.discovery_license_blockers(jsonb) is
  'Returns the reasons a discovery source licence blocks enabling. Empty array means collection is allowed. Kept in sync with BACKEND/src/discovery/license.js.';

-- ---------------------------------------------------------------------
-- Shared helper: validate + normalise licence metadata into config
-- ---------------------------------------------------------------------
-- p_existing_config is the stored row config (or NULL for a new source).
-- Provided licence keys overlay the existing ones so a partial update never
-- resets previously recorded review data. Keys absent from BOTH end up as
-- governed defaults.
create or replace function public.discovery_license_validate(
  p_config jsonb,
  p_existing_config jsonb default null)
returns jsonb
language plpgsql
stable
set search_path = public
as $$
declare
  v_license jsonb;
  v_existing jsonb;
  v_class text;
  v_review text;
begin
  if p_config is null or jsonb_typeof(p_config) <> 'object' then
    raise exception 'config must be a JSON object';
  end if;

  v_license := coalesce(p_config -> 'license', '{}'::jsonb);
  if jsonb_typeof(v_license) <> 'object' then
    raise exception 'config.license must be a JSON object';
  end if;

  v_existing := coalesce(p_existing_config -> 'license', '{}'::jsonb);
  if jsonb_typeof(v_existing) <> 'object' then
    v_existing := '{}'::jsonb;
  end if;

  -- Overlay: provided keys win, existing keys survive a partial update.
  v_license := v_existing || v_license;

  v_class := coalesce(nullif(trim(v_license ->> 'license_class'), ''), 'unknown');
  if v_class not in ('open', 'permission_required', 'non_commercial_only',
                     'restricted', 'unknown') then
    raise exception 'license.license_class must be one of: open, permission_required, non_commercial_only, restricted, unknown';
  end if;

  v_review := nullif(trim(v_license ->> 'last_license_review'), '');
  if v_review is not null and v_review !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'license.last_license_review must be a YYYY-MM-DD date';
  end if;

  return jsonb_set(
    p_config,
    '{license}',
    jsonb_build_object(
      'license_class', v_class,
      'commercial_approved', coalesce((v_license ->> 'commercial_approved')::boolean, false),
      'attribution_required', coalesce((v_license ->> 'attribution_required')::boolean, false),
      'attribution_text', v_license -> 'attribution_text',
      'allowed_usage', v_license -> 'allowed_usage',
      'content_storage', v_license -> 'content_storage',
      'permission_reference', v_license -> 'permission_reference',
      'last_license_review', v_review
    ),
    true
  );
end;
$$;

comment on function public.discovery_license_validate(jsonb, jsonb) is
  'Validates config.license against the stored config, overlays partial licence updates and fills the governed defaults (unknown / not commercially approved).';

-- ---------------------------------------------------------------------
-- upsert_discovery_source: licence-aware create and update
-- ---------------------------------------------------------------------
create or replace function public.upsert_discovery_source(
  p_id uuid,
  p_name text,
  p_source_type text,
  p_base_url text,
  p_terms_url text default null,
  p_license_note text default null,
  p_is_enabled boolean default false,
  p_requires_credentials boolean default false,
  p_rate_limit_seconds integer default 3600,
  p_config jsonb default '{}'::jsonb)
returns public.discovery_sources
language plpgsql security definer
set search_path = public
as $$
declare
  v_row public.discovery_sources;
  v_slug text;
  v_config jsonb;
  v_blockers text[];
  v_effective_enabled boolean;
begin
  if not public.is_super_admin() then
    raise exception 'Only a Super Admin can manage discovery sources' using errcode = '42501';
  end if;
  if p_source_type not in ('json', 'rss', 'html') then
    raise exception 'Unsupported source type: %', p_source_type;
  end if;
  if p_base_url !~* '^https?://' then
    raise exception 'base_url must start with http:// or https://';
  end if;

  v_slug := lower(regexp_replace(trim(p_name), '[^a-zA-Z0-9]+', '-', 'g'));
  v_slug := trim(both '-' from v_slug);
  if char_length(v_slug) < 2 then
    raise exception 'The source name must contain letters or numbers';
  end if;

  if p_id is null then
    v_config := public.discovery_license_validate(coalesce(p_config, '{}'::jsonb), null);
    v_effective_enabled := coalesce(p_is_enabled, false);
  else
    select * into v_row
    from public.discovery_sources
    where id = p_id;
    if not found then
      raise exception 'Discovery source not found' using errcode = 'P0002';
    end if;

    -- Preserve 014 semantics: a NULL p_config keeps the stored config. The
    -- stored licence overlays any partial licence keys in p_config.
    v_config := public.discovery_license_validate(
      case when p_config is null then v_row.config else p_config end,
      v_row.config);

    -- The effective enabled state decides the governance gate: keeping an
    -- existing source enabled must pass the same blockers as a fresh enable.
    v_effective_enabled := coalesce(p_is_enabled, v_row.is_enabled);
  end if;

  v_blockers := public.discovery_license_blockers(v_config);
  if v_effective_enabled and array_length(v_blockers, 1) > 0 then
    raise exception 'This source cannot be enabled: %', array_to_string(v_blockers, '. ')
      using errcode = 'P0001';
  end if;

  if p_id is null then
    insert into public.discovery_sources (
      name, slug, source_type, base_url, terms_url, license_note,
      is_enabled, requires_credentials, rate_limit_seconds, config, created_by)
    values (
      trim(p_name), v_slug, p_source_type, trim(p_base_url), p_terms_url,
      p_license_note, coalesce(p_is_enabled, false),
      coalesce(p_requires_credentials, false),
      greatest(60, least(coalesce(p_rate_limit_seconds, 3600), 604800)),
      v_config, auth.uid())
    returning * into v_row;
  else
    update public.discovery_sources
    set name = trim(p_name),
        slug = v_slug,
        source_type = p_source_type,
        base_url = trim(p_base_url),
        terms_url = p_terms_url,
        license_note = p_license_note,
        is_enabled = coalesce(p_is_enabled, is_enabled),
        requires_credentials = coalesce(p_requires_credentials, requires_credentials),
        rate_limit_seconds = greatest(60, least(coalesce(p_rate_limit_seconds, rate_limit_seconds), 604800)),
        config = v_config,
        last_error = case when coalesce(p_is_enabled, is_enabled) then last_error else null end
    where id = p_id
    returning * into v_row;

    if not found then
      raise exception 'Discovery source not found' using errcode = 'P0002';
    end if;
  end if;

  return v_row;
end;
$$;

-- ---------------------------------------------------------------------
-- set_discovery_source_enabled: licence-gated enabling
-- ---------------------------------------------------------------------
create or replace function public.set_discovery_source_enabled(
  p_id uuid, p_enabled boolean)
returns public.discovery_sources
language plpgsql security definer
set search_path = public
as $$
declare
  v_row public.discovery_sources;
  v_blockers text[];
begin
  if not public.is_super_admin() then
    raise exception 'Only a Super Admin can enable or disable discovery sources' using errcode = '42501';
  end if;

  select * into v_row
  from public.discovery_sources
  where id = p_id;

  if not found then
    raise exception 'Discovery source not found' using errcode = 'P0002';
  end if;

  if p_enabled then
    v_blockers := public.discovery_license_blockers(v_row.config);
    if array_length(v_blockers, 1) > 0 then
      raise exception 'This source cannot be enabled: %',
        array_to_string(v_blockers, '. ')
        using errcode = 'P0001';
    end if;
  end if;

  update public.discovery_sources
  set is_enabled = p_enabled,
      last_error = case when p_enabled then last_error else null end
  where id = p_id
  returning * into v_row;

  return v_row;
end;
$$;

-- ---------------------------------------------------------------------
-- Privileges: mirror the 014 grant pattern for the new helpers
-- ---------------------------------------------------------------------
revoke all on function public.discovery_license_blockers(jsonb) from public, anon;
revoke all on function public.discovery_license_validate(jsonb, jsonb) from public, anon;
grant execute on function public.discovery_license_blockers(jsonb) to authenticated, service_role;
grant execute on function public.discovery_license_validate(jsonb, jsonb) to authenticated, service_role;
