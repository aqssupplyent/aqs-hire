-- AQS Hire: DO berasingan untuk setiap kenderaan dalam satu job
-- j.do = DO pemandu utama, j.doX[driverId] = DO pemandu / kenderaan tambahan.
-- Jalankan selepas 011. Selamat dijalankan semula. Tampal satu bahagian setiap kali.

-- Bahagian 1: lajur pemandu pada pautan PIC + fungsi nombor DO terbesar
alter table public.pic_links add column if not exists drv text;

create or replace function public.do_max(p_org text) returns int language sql stable security definer set search_path = public as $$
  select coalesce(max(x), 0) from (
    select nullif(regexp_replace(coalesce(data->'do'->>'no',''), '\D', '', 'g'), '')::int as x from public.jobs where org = p_org
    union all
    select nullif(regexp_replace(coalesce(v->>'no',''), '\D', '', 'g'), '')::int
      from public.jobs, jsonb_each(case when jsonb_typeof(data->'doX') = 'object' then data->'doX' else '{}'::jsonb end) as e(k, v)
      where org = p_org
  ) t;
$$;
revoke all on function public.do_max(text) from public;

-- Bahagian 2: PIC baca DO (ikut kenderaan)
create or replace function public.pic_job(p_token text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.pic_links%rowtype; c jsonb; j record; cu jsonb; dr jsonb; dn jsonb;
begin
  select * into l from public.pic_links where token = p_token;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if l.used_at is not null then return jsonb_build_object('error','used'); end if;
  if l.expires_at < now() then return jsonb_build_object('error','expired'); end if;
  select id, data into j from public.jobs where org = l.org and id = l.job_id;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if coalesce(l.drv,'') = '' then dn := j.data->'do'; dr := j.data->'doDraft';
  else dn := j.data->'doX'->l.drv; dr := j.data->'doDraftX'->l.drv; end if;
  if coalesce(dn->>'status','') = 'signed' then return jsonb_build_object('error','used'); end if;
  if dr is null then return jsonb_build_object('error','no_draft'); end if;
  select data into c from public.config where org = l.org and id = 'company';
  select data into cu from public.customers where org = l.org and id = j.data->>'customerId';
  return jsonb_build_object('org', l.org, 'id', j.id, 'slot', coalesce(l.drv,''), 'draft', dr,
    'job', jsonb_build_object('no',j.data->>'no','site',j.data->>'site','po',j.data->>'po','supervisor',j.data->>'supervisor','startDate',j.data->>'startDate','customerId',j.data->>'customerId','customerName',j.data->>'customerName','fleet',j.data->>'fleet'),
    'customer', jsonb_build_object('name',coalesce(cu->>'name', j.data->>'customerName'),'address',cu->>'address'),
    'company', jsonb_build_object('name',c->>'name','regNo',c->>'regNo','address',c->>'address','phone',c->>'phone','email',c->>'email','logo',c->>'logo','doRemarks',c->>'doRemarks','doPad',c->'doPad','doNext',c->'doNext','invTemplate',c->>'invTemplate'));
end $$;
revoke all on function public.pic_job(text) from public;
grant execute on function public.pic_job(text) to anon, authenticated;

-- Bahagian 3: PIC tandatangan (ikut kenderaan)
create or replace function public.pic_submit(p_token text, p_receiver jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.pic_links%rowtype; c jsonb; jd jsonb; nd jsonb; dr jsonb; dn jsonb; mx int; pad int; no text; rec jsonb; d text; alldone boolean;
begin
  select * into l from public.pic_links where token = p_token for update;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if l.used_at is not null then return jsonb_build_object('error','used'); end if;
  if l.expires_at < now() then return jsonb_build_object('error','expired'); end if;
  select data into jd from public.jobs where org = l.org and id = l.job_id for update;
  if jd is null then return jsonb_build_object('error','not_found'); end if;
  d := coalesce(l.drv,'');
  if d = '' then dn := jd->'do'; dr := jd->'doDraft'; else dn := jd->'doX'->d; dr := jd->'doDraftX'->d; end if;
  if coalesce(dn->>'status','') = 'signed' then return jsonb_build_object('error','used'); end if;
  if dr is null then return jsonb_build_object('error','no_draft'); end if;
  if coalesce(p_receiver->>'name','') = '' or coalesce(p_receiver->>'sig','') = '' then return jsonb_build_object('error','incomplete'); end if;
  if length(p_receiver::text) > 300000 then return jsonb_build_object('error','too_large'); end if;
  select data into c from public.config where org = l.org and id = 'company';
  mx := greatest(coalesce(nullif(c->>'doNext','')::int, case when l.org = 'aqs' then 20164 else 1 end) - 1, public.do_max(l.org));
  pad := coalesce(nullif(c->>'doPad','')::int, 0);
  no := (mx + 1)::text;
  if length(no) < pad then no := lpad(no, pad, '0'); end if;
  rec := dr || jsonb_build_object('receiver', jsonb_build_object('name', upper(p_receiver->>'name'), 'ic', coalesce(p_receiver->>'ic',''), 'sig', p_receiver->>'sig', 'signedAt', now()),
           'no', no, 'status', 'signed', 'submittedAt', now(), 'via', 'pic_link');
  if d = '' then nd := (jd - 'doDraft') || jsonb_build_object('do', rec);
  else nd := jd || jsonb_build_object('doX', coalesce(jd->'doX','{}'::jsonb) || jsonb_build_object(d, rec), 'doDraftX', coalesce(jd->'doDraftX','{}'::jsonb) - d); end if;
  -- siap bila DO utama dan DO setiap pemandu tambahan sudah ditandatangani
  alldone := coalesce(nd->'do'->>'status','') = 'signed' and not exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(nd->'driverIds') = 'array' then nd->'driverIds' else '[]'::jsonb end) x
    where x <> '' and x <> coalesce(nd->>'driverId','') and coalesce(nd->'doX'->x->>'status','') <> 'signed');
  if alldone then nd := nd || jsonb_build_object('status', 'done', 'endDate', coalesce(nullif(nd->>'endDate',''), rec->>'date')); end if;
  nd := nd || jsonb_build_object('log', coalesce(nd->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_object('t', now(), 'by', 'PIC: ' || upper(p_receiver->>'name'), 'msg', 'DO ' || no || coalesce(' (' || nullif(rec->>'lorryReg','') || ')', '') || ' ditandatangani oleh ' || upper(p_receiver->>'name') || ' (pautan PIC)')));
  update public.jobs set data = nd, updated_at = now(), updated_by = 'pic-link' where org = l.org and id = l.job_id;
  update public.pic_links set used_at = now() where token = p_token;
  return jsonb_build_object('ok', true, 'no', no);
end $$;
revoke all on function public.pic_submit(text, jsonb) from public;
grant execute on function public.pic_submit(text, jsonb) to anon, authenticated;

-- Bahagian 4: DO vendor (satu job) ikut nombor DO terbesar termasuk DO kenderaan tambahan
create or replace function public.vendor_submit_job_do(p_token text, p_job_id text, p_do jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.do_links%rowtype; c jsonb; ids text[]; mx int; pad int; no text; rec jsonb;
begin
  select * into l from public.do_links where token = p_token for update;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if l.used_at is not null then return jsonb_build_object('error','used'); end if;
  if l.expires_at < now() then return jsonb_build_object('error','expired'); end if;
  ids := coalesce(l.job_ids, array[l.job_id]);
  if not (p_job_id = any(ids)) then return jsonb_build_object('error','not_found'); end if;
  if exists (select 1 from public.jobs where org = l.org and id = p_job_id and coalesce(data->'do'->>'status','') = 'signed') then return jsonb_build_object('error','already'); end if;
  if coalesce(p_do->'receiver'->>'name','') = '' or coalesce(p_do->'receiver'->>'sig','') = '' or coalesce(p_do->'issuer'->>'sig','') = '' then return jsonb_build_object('error','incomplete'); end if;
  if length(p_do::text) > 400000 then return jsonb_build_object('error','too_large'); end if;
  select data into c from public.config where org = l.org and id = 'company';
  mx := greatest(coalesce(nullif(c->>'doNext','')::int, case when l.org = 'aqs' then 20164 else 1 end) - 1, public.do_max(l.org));
  pad := coalesce(nullif(c->>'doPad','')::int, 0);
  no := (mx + 1)::text;
  if length(no) < pad then no := lpad(no, pad, '0'); end if;
  rec := p_do || jsonb_build_object('no', no, 'status', 'signed', 'submittedAt', now(), 'via', 'vendor_link');
  update public.jobs set data = data || jsonb_build_object('do', rec, 'status', 'done', 'endDate', coalesce(nullif(data->>'endDate',''), rec->>'date'),
      'log', coalesce(data->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_object('t', now(), 'by', 'Vendor: ' || coalesce(p_do->'issuer'->>'name',''), 'msg', 'DO ' || no || ' ditandatangani oleh ' || (p_do->'receiver'->>'name') || ' (pautan vendor)'))),
    updated_at = now(), updated_by = 'vendor-link'
  where org = l.org and id = p_job_id;
  if not exists (select 1 from public.jobs where org = l.org and id = any(ids) and coalesce(data->'do'->>'status','') <> 'signed') then
    update public.do_links set used_at = now() where token = p_token;
  end if;
  return jsonb_build_object('ok', true, 'no', no);
end $$;
revoke all on function public.vendor_submit_job_do(text, text, jsonb) from public;
grant execute on function public.vendor_submit_job_do(text, text, jsonb) to anon, authenticated;
