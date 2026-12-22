// AQS Hire: kalendar job (langganan iPhone / Google Calendar, format ICS)
// Supabase → Edge Functions → nama fungsi: quick-processor di projek AQS (Verify JWT: OFF)
// Pautan: https://<projek>.supabase.co/functions/v1/quick-processor?t=<token>
// Token disimpan dalam jadual config (id = "calendar") untuk setiap syarikat, dijana dari Tetapan.
import { createClient } from "npm:@supabase/supabase-js@2.57.4";

const DAY = 864e5;
const ymd = (d: Date) => d.toISOString().slice(0, 10).replace(/-/g, "");
const addDay = (iso: string, n: number) => new Date(Date.parse(iso + "T00:00:00Z") + n * DAY);
const esc = (s: unknown) => String(s ?? "").replace(/\\/g, "\\\\").replace(/;/g, "\\;").replace(/,/g, "\\,").replace(/\r?\n/g, "\\n");
// lipat baris panjang (RFC 5545: maksimum 75 bait)
function fold(line: string): string {
  const enc = new TextEncoder();
  if (enc.encode(line).length <= 74) return line;
  const out: string[] = [];
  let cur = "";
  for (const ch of line) {
    if (enc.encode(cur + ch).length > 73) { out.push(cur); cur = " " + ch; } else cur += ch;
  }
  out.push(cur);
  return out.join("\r\n");
}
const N = (x: unknown) => String(x || "").toUpperCase().replace(/\s+/g, " ").trim();
const ST: Record<string, string> = { confirmed: "Disahkan", ongoing: "Sedang Berjalan", done: "Selesai" };

Deno.serve(async (req) => {
  const t = new URL(req.url).searchParams.get("t") || "";
  if (!/^[a-f0-9]{32,64}$/.test(t)) return new Response("Not found", { status: 404 });
  const URL_ = Deno.env.get("SUPABASE_URL")!;
  // deno-lint-ignore no-explicit-any
  const pick = (name: string): string => { try { const o: any = JSON.parse(Deno.env.get(name) || "{}"); return String(o.default || Object.values(o)[0] || ""); } catch (_) { return ""; } };
  const SRK = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || pick("SUPABASE_SECRET_KEYS");
  if (!SRK) return new Response("missing_keys", { status: 500 });
  const db = createClient(URL_, SRK, { auth: { persistSession: false } });

  const { data: cal } = await db.from("config").select("org,data").eq("id", "calendar").eq("data->>token", t).maybeSingle();
  if (!cal) return new Response("Not found", { status: 404 });
  const org = cal.org;

  // deno-lint-ignore no-explicit-any
  const all = async (table: string): Promise<any[]> => {
    // deno-lint-ignore no-explicit-any
    let out: any[] = [];
    for (let from = 0; ; from += 1000) {
      let q = db.from(table).select("id,data").range(from, from + 999);
      if (org) q = q.eq("org", org);
      const { data, error } = await q;
      if (error || !data) break;
      out = out.concat(data);
      if (data.length < 1000) break;
    }
    return out;
  };
  const [jobs, assets, custs, cfg] = await Promise.all([all("jobs"), all("assets"), all("customers"), all("config")]);
  const comp = (cfg.find((c) => c.id === "company") || {}).data || {};
  const asset = (id: string) => (assets.find((a) => a.id === id) || {}).data || {};
  const cust = (id: string) => (custs.find((c) => c.id === id) || {}).data || {};
  // deno-lint-ignore no-explicit-any
  const drivers: any[] = Array.isArray(comp.drivers) ? comp.drivers : [];

  const now = Date.now(), from = now - 60 * DAY, to = now + 365 * DAY;
  const stamp = new Date().toISOString().replace(/[-:]/g, "").slice(0, 15) + "Z";
  const L: string[] = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//AQS Hire//Jobs//MS", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
    "X-WR-CALNAME:" + esc("Job " + (comp.name || org || "AQS")), "X-WR-TIMEZONE:Asia/Kuala_Lumpur",
    "REFRESH-INTERVAL;VALUE=DURATION:PT1H", "X-PUBLISHED-TTL:PT1H",
  ];
  for (const r of jobs) {
    const j = r.data || {};
    if (!ST[j.status] || !j.startDate) continue;
    const s = Date.parse(j.startDate + "T00:00:00Z"), e = Date.parse((j.endDate || j.startDate) + "T00:00:00Z");
    if (!(s <= to) || !((e || s) >= from)) continue;
    const cu = j.customerId ? cust(j.customerId).name : j.customerName;
    const plates: string[] = [];
    const drv: string[] = [];
    const ids = [j.driverId].concat(Array.isArray(j.driverIds) ? j.driverIds : []).filter(Boolean);
    ids.forEach((id: string) => { const d = drivers.find((x) => x.id === id); if (d) { if (d.name) drv.push(d.name); if (d.plate) plates.push(N(d.plate)); } });
    // deno-lint-ignore no-explicit-any
    (j.lines || []).forEach((l: any) => {
      if (l && l.assetId === "VENDOR") { if (l.vPlate) plates.push(N(l.vPlate) + " (sewa)"); return; }
      const a = asset(l && l.assetId); if (a.plate) plates.push(N(a.plate));
    });
    if (j.fleet === "vendor") plates.push(N(j.vendorPlate || j.vendorName || "VENDOR") + " (vendor)");
    const pl = [...new Set(plates)];
    const icon = j.status === "done" ? "✓ " : j.status === "ongoing" ? "▶ " : "";
    const summary = icon + [j.no, cu, pl.join(", ")].filter(Boolean).join(" · ");
    const loc = j.dropoff || j.site || j.pickup || "";
    const desc = [
      "Status: " + ST[j.status],
      cu ? "Pelanggan: " + cu : "",
      j.site ? "Projek / Tapak: " + j.site : "",
      j.pickup || j.dropoff ? "Pickup → Dropoff: " + (j.pickup || "-") + " → " + (j.dropoff || "-") : "",
      j.load ? "Muatan: " + j.load : "",
      j.supervisor ? "PIC: " + j.supervisor : "",
      drv.length ? "Pemandu: " + [...new Set(drv)].join(", ") : (j.operator ? "Pemandu: " + j.operator : ""),
      pl.length ? "Lori: " + pl.join(", ") : "",
      j.po ? "PO: " + j.po : "",
    ].filter(Boolean).join("\n");
    L.push(
      "BEGIN:VEVENT",
      "UID:" + r.id + "@" + (org || "aqs") + ".aqs-hire",
      "DTSTAMP:" + stamp,
      "DTSTART;VALUE=DATE:" + ymd(new Date(s)),
      "DTEND;VALUE=DATE:" + ymd(addDay(j.endDate && j.endDate >= j.startDate ? j.endDate : j.startDate, 1)),
      fold("SUMMARY:" + esc(summary)),
      ...(loc ? [fold("LOCATION:" + esc(loc))] : []),
      fold("DESCRIPTION:" + esc(desc)),
      "STATUS:CONFIRMED",
      "TRANSP:TRANSPARENT",
      "END:VEVENT",
    );
  }
  L.push("END:VCALENDAR");
  return new Response(L.join("\r\n") + "\r\n", {
    headers: { "Content-Type": "text/calendar; charset=utf-8", "Cache-Control": "no-cache, max-age=0", "Content-Disposition": 'inline; filename="aqs-job.ics"' },
  });
});
