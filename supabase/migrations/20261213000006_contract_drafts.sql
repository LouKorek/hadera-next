-- Hadera Next · 0006 · contracts produced by the system
-- A draft is the filled term sheet of one of the club's own agreements (the wording itself lives in public/contracts).
-- The system fills the wording with the draft and the browser prints it to a PDF; the signed scan, when it comes back,
-- is the contract's document as before. Seen and written only by those who may see / edit contracts.
-- Safe to run again.

create table if not exists public.contract_drafts (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  seq int not null,                                  -- running number of the club's documents, shown as the document number
  kind text not null,
  player_id uuid references public.players(id) on delete set null,
  season_id uuid references public.seasons(id) on delete set null,
  title text not null,                               -- the file name, without the ending
  data jsonb not null default '{}',                  -- the fields of the term sheet, as typed
  status text not null default 'draft',
  issued_at timestamptz,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (project_id, seq)
);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'contract_drafts_kind_ok') then
    alter table public.contract_drafts add constraint contract_drafts_kind_ok check (kind in ('youth-minor', 'youth-adult', 'senior', 'loan', 'termination'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'contract_drafts_status_ok') then
    alter table public.contract_drafts add constraint contract_drafts_status_ok check (status in ('draft', 'issued'));
  end if;
end $$;
create index if not exists contract_drafts_player on public.contract_drafts (player_id);

-- A file name that every system accepts: no characters Windows forbids, no doubled spaces, not too long.
create or replace function public.safe_file_name(p text) returns text language sql immutable as $$
  select left(trim(both ' .' from regexp_replace(regexp_replace(coalesce(p, ''), '[\\/:*?"<>|\u0000-\u001f]+', ' ', 'g'), '\s+', ' ', 'g')), 140)
$$;

create or replace function public.contract_draft_save(p_id uuid, p_kind text, p_player uuid, p_season uuid, p_title text, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := public.my_project(); v_id uuid := p_id; v_seq int; v_title text := public.safe_file_name(p_title);
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  if v_title = '' then raise exception 'err.title_required'; end if;
  if p_player is not null and not exists (select 1 from public.players where id = p_player and project_id = v_proj) then raise exception 'err.not_found'; end if;
  if v_id is null then
    perform pg_advisory_xact_lock(hashtext('contract_drafts:' || v_proj::text));
    select coalesce(max(seq), 0) + 1 into v_seq from public.contract_drafts where project_id = v_proj;
    insert into public.contract_drafts (project_id, seq, kind, player_id, season_id, title, data)
    values (v_proj, v_seq, p_kind, p_player, p_season, v_title, coalesce(p_data, '{}')) returning id into v_id;
  else
    update public.contract_drafts set kind = p_kind, player_id = p_player, season_id = p_season, title = v_title, data = coalesce(p_data, '{}'),
           updated_by = auth.uid(), updated_at = now()
     where id = v_id and project_id = v_proj and status = 'draft' returning seq into v_seq;
    if v_seq is null then raise exception 'err.draft_locked'; end if;
  end if;
  return jsonb_build_object('id', v_id, 'seq', v_seq, 'title', v_title);
end $$;

-- "Issued" = the text went out for signature; from here the draft is kept as it was. A copy can be made to change it.
create or replace function public.contract_draft_issue(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  update public.contract_drafts set status = 'issued', issued_at = now(), updated_by = auth.uid(), updated_at = now()
   where id = p_id and project_id = public.my_project() and status = 'draft';
  if not found then raise exception 'err.draft_locked'; end if;
end $$;

create or replace function public.contract_draft_delete(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  delete from public.contract_drafts where id = p_id and project_id = public.my_project() and status = 'draft';
  if not found then raise exception 'err.draft_locked'; end if;
end $$;

revoke execute on function public.contract_draft_save(uuid,text,uuid,uuid,text,jsonb), public.contract_draft_issue(uuid), public.contract_draft_delete(uuid) from public, anon;
grant execute on function public.contract_draft_save(uuid,text,uuid,uuid,text,jsonb), public.contract_draft_issue(uuid), public.contract_draft_delete(uuid) to authenticated;
grant execute on function public.safe_file_name(text) to authenticated;

alter table public.contract_drafts enable row level security;
drop policy if exists contract_drafts_read on public.contract_drafts;
create policy contract_drafts_read on public.contract_drafts for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts')));
grant select on public.contract_drafts to authenticated;
