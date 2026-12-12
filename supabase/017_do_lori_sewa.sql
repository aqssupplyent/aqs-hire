-- AQS Hire: DO untuk lori sewa dalam job lori sendiri (slot "V:<no. lori sewa>")
-- Jalankan selepas 015. Selamat dijalankan semula. Tampal semua sekali (satu bahagian).

-- Satu bahagian sahaja: PIC tandatangan. Job hanya "Selesai" bila DO lori sendiri DAN DO lori sewa sudah ditandatangani.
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
    where x <> '' and x <> coalesce(nd->>'driverId','') and coalesce(nd->'doX'->x->>'status','') <> 'signed')
    -- dan DO setiap lori sewa (baris "LORI SEWA / VENDOR" yang ada no. lori sewa)
    and not exists (
    select 1 from jsonb_array_elements(case when jsonb_typeof(nd->'lines') = 'array' then nd->'lines' else '[]'::jsonb end) ln
    where coalesce(nd->>'fleet','') <> 'vendor' and ln->>'assetId' = 'VENDOR' and btrim(coalesce(ln->>'vPlate','')) <> ''
      and coalesce(nd->'doX'->('V:' || upper(btrim(regexp_replace(ln->>'vPlate', '\s+', ' ', 'g'))))->>'status','') <> 'signed');
  if alldone then nd := nd || jsonb_build_object('status', 'done', 'endDate', coalesce(nullif(nd->>'endDate',''), rec->>'date')); end if;
  nd := nd || jsonb_build_object('log', coalesce(nd->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_object('t', now(), 'by', 'PIC: ' || upper(p_receiver->>'name'), 'msg', 'DO ' || no || coalesce(' (' || nullif(rec->>'lorryReg','') || ')', '') || ' ditandatangani oleh ' || upper(p_receiver->>'name') || ' (pautan PIC)')));
  update public.jobs set data = nd, updated_at = now(), updated_by = 'pic-link' where org = l.org and id = l.job_id;
  update public.pic_links set used_at = now() where token = p_token;
  return jsonb_build_object('ok', true, 'no', no);
end $$;
revoke all on function public.pic_submit(text, jsonb) from public;
grant execute on function public.pic_submit(text, jsonb) to anon, authenticated;
