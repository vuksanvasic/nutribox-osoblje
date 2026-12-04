-- =====================================================================
-- NUTRIBOX OSOBLJE — izmena 04 (04.12.2026): proizvodni nalog po komponenti
--   · kuvar upisuje nalog po komponenti: namirnice (+ otpad pri čišćenju),
--     dobijeno, neutrošeno (bačeno) i topli obrok (pojeli zaposleni)
--   · komponenta može da koristi drugu komponentu istog naloga
--     (npr. losos mus koristi pečen losos) — ta ne skida se sa stanja dva puta
--   · iz naloga se sami prave nacrti u magacinu:
--       Utrošak   (src_table 'production')        — ono što je otišlo korisnicima
--       Otpis     (src_table 'production_otpis')  — otpad pri čišćenju + neutrošeno
--       Otpis     (src_table 'production_topli')  — topli obrok (prikazuje se odvojeno)
--     neutrošeno i topli obrok preračunavaju se na sirove namirnice
--     srazmerno recepturi komponente
--   · proknjižen dokument se više ne menja iz naloga (kao i do sada)
-- Može da se pokrene više puta bez štete.
-- =====================================================================

alter table public.production_items add column if not exists grp int;
alter table public.production_items add column if not exists neutroseno numeric;
alter table public.production_items add column if not exists topli numeric;
alter table public.production_items add column if not exists otpad numeric;
do $$ begin
  alter table public.production_items add constraint production_items_extra_check
    check (coalesce(neutroseno,0) >= 0 and coalesce(topli,0) >= 0 and coalesce(otpad,0) >= 0);
exception when duplicate_object then null; end $$;

-- grami / mililitri za poređenje količina komponente
create or replace function public.prod_base(q numeric, u text) returns numeric
language sql immutable as $$
  select coalesce(q,0) * case u when 'kg' then 1000 when 'l' then 1000 else 1 end
$$;

-- ---------------------------------------------------------------------
-- Ponovo složi nacrte utroška, otpisa i toplog obroka za jedan nalog
-- ---------------------------------------------------------------------
create or replace function public.production_post(pid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  p public.production;
  fn jsonb := '{}'; ft jsonb := '{}';      -- udeo neutrošenog / toplog po komponenti (grp)
  c record; e record; i record; t record;
  n int; nm text; v numeric; did uuid; st text; meal text; srt int;
  comps jsonb := '{}';                     -- lower(naziv komponente) -> grp
begin
  select * into p from public.production where id = pid;

  if p.id is not null then
    meal := case p.meal when 'dorucak' then 'doručak' when 'uzina' then 'užina' when 'rucak' then 'ručak' else 'večera' end;
    -- komponente naloga
    for c in select grp, lower(trim(name)) nm, prod_base(qty,unit) dob, prod_base(neutroseno,unit) neu, prod_base(topli,unit) top
             from public.production_items where production_id = pid and kind = 'dobijeno' and grp is not null loop
      comps := comps || jsonb_build_object(c.nm, c.grp);
      fn := fn || jsonb_build_object(c.grp::text, case when c.dob > 0 then least(c.neu / c.dob, 1) else 0 end);
      ft := ft || jsonb_build_object(c.grp::text, case when c.dob > 0 then least(c.top / c.dob, 1) else 0 end);
    end loop;
    -- komponenta koja ulazi u drugu komponentu dobija i njen udeo neutrošenog / toplog
    for n in 1..5 loop
      for c in select grp, lower(trim(name)) nm, prod_base(qty,unit) dob, prod_base(neutroseno,unit) neu, prod_base(topli,unit) top
               from public.production_items where production_id = pid and kind = 'dobijeno' and grp is not null loop
        if c.dob <= 0 then continue; end if;
        select coalesce(sum(prod_base(u.qty,u.unit) * coalesce((fn->>u.grp::text)::numeric,0)),0) as sn,
               coalesce(sum(prod_base(u.qty,u.unit) * coalesce((ft->>u.grp::text)::numeric,0)),0) as st
          into e
          from public.production_items u
         where u.production_id = pid and u.kind = 'utroseno' and u.grp is not null and u.grp <> c.grp
           and lower(trim(u.name)) = c.nm;
        fn := fn || jsonb_build_object(c.grp::text, least((c.neu + e.sn) / c.dob, 1));
        ft := ft || jsonb_build_object(c.grp::text, least((c.top + e.st) / c.dob, 1 - least((c.neu + e.sn) / c.dob, 1)));
      end loop;
    end loop;
  end if;

  for t in select * from (values ('utrosak','production',1),('otpis','production_otpis',2),('otpis','production_topli',3)) v(kind, src, k) loop
    did := null; st := null;
    select id, status into did, st from public.inv_docs where src_table = t.src and src_id = pid;
    if did is not null and st <> 'nacrt' then continue; end if;      -- proknjiženo: izmenu radi admin ručno
    if did is not null then delete from public.inv_lines where doc_id = did; end if;
    if p.id is null then
      if did is not null then delete from public.inv_docs where id = did; end if;
      continue;
    end if;

    srt := 0;
    for i in select * from public.production_items
              where production_id = pid and kind = 'utroseno'
                and not (grp is not null and comps ? lower(trim(name))     -- druga komponenta istog naloga nije sa stanja
                         and (comps->>lower(trim(name)))::int <> grp)
              order by grp nulls first, ctid loop
      for e in select * from (values
          (1, i.qty * (1 - coalesce((fn->>i.grp::text)::numeric,0) - coalesce((ft->>i.grp::text)::numeric,0)), null::text),
          (2, coalesce(i.otpad,0), 'otpad pri čišćenju'),
          (2, i.qty * coalesce((fn->>i.grp::text)::numeric,0), 'neutrošeno'),
          (3, i.qty * coalesce((ft->>i.grp::text)::numeric,0), 'topli obrok')) x(k, q, why)
        where x.k = t.k loop
        v := round(e.q, case when i.unit in ('kg','l') then 3 else 1 end);
        if v is null or v <= 0 then continue; end if;
        if did is null then
          insert into public.inv_docs (kind, doc_date, src_table, src_id, created_by, note)
          values (t.kind, p.work_date, t.src, p.id, p.created_by,
                  case t.k when 1 then 'Proizvodni nalog — ' when 2 then 'Otpad i neutrošeno — nalog ' else 'Topli obrok — nalog ' end
                  || meal || ' (' || p.signed_name || ')')
          returning id into did;
        end if;
        select string_agg(d.name, ', ') into nm from public.production_items d
         where d.production_id = pid and d.kind = 'dobijeno' and d.grp = i.grp;
        srt := srt + 1;
        insert into public.inv_lines (doc_id, sort, item_id, name, kind, qty, unit, reason, src_id)
        values (did, srt, public.inv_match(i.name), i.name, 'roba', v, i.unit,
                case when e.why is null then nullif(nm, '')
                     else e.why || coalesce(' (' || nullif(nm,'') || ')', '') || ' — ' || p.signed_name end,
                i.id);
      end loop;
    end loop;

    if did is not null then
      if srt = 0 then
        delete from public.inv_docs where id = did;                  -- nema više stavki
      else
        update public.inv_docs set doc_date = p.work_date,
          note = case t.k when 1 then 'Proizvodni nalog — ' when 2 then 'Otpad i neutrošeno — nalog ' else 'Topli obrok — nalog ' end
                 || meal || ' (' || p.signed_name || ')'
         where id = did;
      end if;
    end if;
  end loop;
end $$;

-- stari okidač (stavka po stavka) zamenjuje se jednim slaganjem na kraju transakcije
drop trigger if exists inv_from_production_item on public.production_items;
create or replace function public.production_items_sync() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.production_post(coalesce(new.production_id, old.production_id));
  return null;
end $$;
drop trigger if exists production_items_sync on public.production_items;
create constraint trigger production_items_sync after insert or delete on public.production_items
  deferrable initially deferred for each row execute function public.production_items_sync();

-- ---------------------------------------------------------------------
-- Čuvanje naloga po komponentama
-- p_comps: [{name, qty, unit, neutroseno, topli, used:[{name, qty, unit, otpad}]}]
-- ---------------------------------------------------------------------
create or replace function public.production_save2(p_id uuid, p_date date, p_meal text, p_comps jsonb, p_note text, p_signed text)
returns uuid language plpgsql security definer set search_path = public as $$
declare nid uuid := p_id; c jsonb; u jsonb; g int := 0; pr public.production; q numeric; nu numeric; tp numeric; ot numeric;
begin
  if not public.is_member() then raise exception 'Nemaš pristup.'; end if;
  if p_meal not in ('dorucak','uzina','rucak','vecera') then raise exception 'Izaberi obrok.'; end if;
  if jsonb_array_length(coalesce(p_comps,'[]'::jsonb)) = 0 then raise exception 'Upiši bar jednu komponentu.'; end if;
  if length(trim(coalesce(p_signed,''))) < 3 then raise exception 'Potvrdi imenom i prezimenom.'; end if;
  for c in select * from jsonb_array_elements(p_comps) loop
    if length(trim(coalesce(c->>'name',''))) = 0 then raise exception 'Svaka komponenta mora imati naziv.'; end if;
    q := nullif(c->>'qty','')::numeric; nu := coalesce(nullif(c->>'neutroseno','')::numeric,0); tp := coalesce(nullif(c->>'topli','')::numeric,0);
    if q is null or q <= 0 then raise exception 'Upiši koliko je dobijeno: %', c->>'name'; end if;
    if nu < 0 or tp < 0 then raise exception 'Količine ne mogu biti negativne.'; end if;
    if nu + tp > q then raise exception 'Neutrošeno i topli obrok su veći od dobijenog: %', c->>'name'; end if;
    if jsonb_array_length(coalesce(c->'used','[]'::jsonb)) = 0 then raise exception 'Upiši namirnice za: %', c->>'name'; end if;
    for u in select * from jsonb_array_elements(c->'used') loop
      if length(trim(coalesce(u->>'name',''))) = 0 or nullif(u->>'qty','') is null then raise exception 'Svaka namirnica mora imati naziv i količinu (%).', c->>'name'; end if;
      if (u->>'qty')::numeric < 0 or coalesce(nullif(u->>'otpad','')::numeric,0) < 0 then raise exception 'Količine ne mogu biti negativne.'; end if;
    end loop;
  end loop;

  if p_id is not null then
    select * into pr from public.production where id = p_id;
    if not found then raise exception 'Nema tog naloga.'; end if;
    if not (public.is_sef() or (pr.created_by = auth.uid() and pr.created_at > now() - interval '18 hours')) then
      raise exception 'Nalog posle 18 sati menja samo šef kuhinje.'; end if;
    update public.production set work_date = coalesce(p_date, work_date), meal = p_meal, note = nullif(trim(p_note),''),
           signed_name = trim(p_signed), updated_at = now() where id = p_id;
    delete from public.production_items where production_id = p_id;
  else
    insert into public.production (work_date, meal, note, signed_name, created_by)
    values (coalesce(p_date, (now() at time zone 'Europe/Belgrade')::date), p_meal, nullif(trim(p_note),''), trim(p_signed), auth.uid())
    returning id into nid;
  end if;

  for c in select * from jsonb_array_elements(p_comps) loop
    g := g + 1;
    insert into public.production_items (production_id, kind, name, qty, unit, grp, neutroseno, topli)
    values (nid, 'dobijeno', trim(c->>'name'), (c->>'qty')::numeric, coalesce(nullif(c->>'unit',''),'kg'), g,
            nullif(nullif(c->>'neutroseno','')::numeric, 0), nullif(nullif(c->>'topli','')::numeric, 0));
    for u in select * from jsonb_array_elements(c->'used') loop
      ot := nullif(nullif(u->>'otpad','')::numeric, 0);
      insert into public.production_items (production_id, kind, name, qty, unit, grp, otpad)
      values (nid, 'utroseno', trim(u->>'name'), (u->>'qty')::numeric, coalesce(nullif(u->>'unit',''),'kg'), g, ot);
    end loop;
  end loop;
  return nid;
end $$;
grant execute on function public.production_save2(uuid, date, text, jsonb, text, text) to authenticated;
revoke execute on function public.production_post(uuid) from public, anon, authenticated;
