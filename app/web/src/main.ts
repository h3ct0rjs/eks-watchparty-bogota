import { $, h, kv } from "./dom";
import { drawHistogram, type Series } from "./histogram";
import { fmt, summarize } from "./stats";

interface Config {
  site: string;
  sites: Record<string, string>;
  data_enabled: boolean;
  region: string;
}
interface WhoAmI {
  site: string;
  zone: string;
  node: string;
  pod: string;
  instance_type: string;
}
interface Site {
  key: string;
  label: string;
  base: string;
  color: string;
  who?: WhoAmI;
  connectMs?: number;
  samples: number[];
  errors: number;
}

const META: Record<string, { label: string; color: string }> = {
  bogota: { label: "Bogotá", color: "#ffc233" },
  virginia: { label: "N. Virginia", color: "#6cb6ff" },
};
const CONCURRENCY = 4;
let seq = 0;
let sites: Site[] = [];

performance.setResourceTimingBufferSize(4000);

const unique = (base: string, path: string): string => `${base}${path}?_=${Date.now().toString(36)}${seq++}`;

async function getJson<T>(url: string, init?: RequestInit): Promise<T> {
  const r = await fetch(url, { cache: "no-store", ...init });
  const body: unknown = await r.json().catch(() => ({}));
  if (!r.ok) {
    const detail = (body as { detail?: unknown }).detail;
    throw new Error(typeof detail === "string" ? detail : `HTTP ${r.status}`);
  }
  return body as T;
}

/** Tiempo total visto por el navegador: petición + respuesta completa. */
async function timed(url: string): Promise<number> {
  const t0 = performance.now();
  const r = await fetch(url, { cache: "no-store" });
  await r.arrayBuffer();
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return performance.now() - t0;
}

function timing(url: string): PerformanceResourceTiming | undefined {
  return performance.getEntriesByName(url, "resource").at(-1) as PerformanceResourceTiming | undefined;
}

function card(site: Site, ...children: Array<Node | string>): HTMLElement {
  const where = site.who
    ? `${site.who.zone} · ${site.who.instance_type} · pod ${site.who.pod}`
    : new URL(site.base).host;
  return h("article", { class: "card", "data-site": site.key }, h("h3", {}, site.label), h("p", { class: "where" }, where), ...children);
}

const errorNode = (e: unknown): HTMLElement => h("p", { class: "err" }, e instanceof Error ? e.message : String(e));

// ── Latencia ────────────────────────────────────────────────────────────────
function renderLatency(): void {
  $("sites").replaceChildren(
    ...sites.map((s) => {
      const st = summarize(s.samples);
      const stats = h("dl", { class: "stats" });
      for (const [k, v] of [["mín", st.min], ["p50", st.p50], ["p95", st.p95], ["p99", st.p99], ["máx", st.max]] as const) {
        stats.append(h("div", {}, h("dt", {}, k), h("dd", {}, fmt(v))));
      }
      return card(
        s,
        h("div", { class: "big" }, fmt(st.p50), h("small", {}, "ms p50")),
        h("p", { class: "caption" }, `${st.n} respuestas${s.errors ? ` · ${s.errors} errores` : ""}`),
        stats,
      );
    }),
  );
  const series: Series[] = sites.map((s) => ({ label: s.label, color: s.color, samples: s.samples }));
  drawHistogram($<HTMLCanvasElement>("hist"), series);
}

let frame = 0;
function scheduleRender(): void {
  if (frame) return;
  frame = requestAnimationFrame(() => {
    frame = 0;
    renderLatency();
  });
}

async function runSite(site: Site, path: string, total: number): Promise<void> {
  await timed(unique(site.base, path)).catch(() => undefined); // calienta la conexión; no se cuenta
  let launched = 0;
  const worker = async (): Promise<void> => {
    while (launched < total) {
      launched++;
      try {
        site.samples.push(await timed(unique(site.base, path)));
      } catch {
        site.errors++;
      }
      scheduleRender();
    }
  };
  await Promise.all(Array.from({ length: CONCURRENCY }, worker));
}

async function runLatency(ev: Event): Promise<void> {
  ev.preventDefault();
  const button = $<HTMLButtonElement>("run");
  const path = $<HTMLSelectElement>("endpoint").value;
  const total = Math.min(1000, Math.max(10, Number($<HTMLInputElement>("count").value) || 100));
  button.disabled = true;
  button.textContent = "Midiendo…";
  for (const s of sites) {
    s.samples = [];
    s.errors = 0;
  }
  performance.clearResourceTimings();
  await Promise.all(sites.map((s) => runSite(s, path, total))); // los dos sitios en paralelo
  renderLatency();
  button.disabled = false;
  button.textContent = "Lanzar";
}

// ── Ping HTTP ───────────────────────────────────────────────────────────────
async function runPing(): Promise<void> {
  const button = $<HTMLButtonElement>("ping-run");
  button.disabled = true;
  const cards = await Promise.all(
    sites.map(async (s) => {
      const ttfb: number[] = [];
      try {
        for (let i = 0; i < 8; i++) {
          const url = unique(s.base, "/ping");
          await timed(url);
          const t = timing(url);
          if (t && t.requestStart > 0) ttfb.push(t.responseStart - t.requestStart);
          if (t && t.connectEnd - t.connectStart > 0) s.connectMs = t.connectEnd - t.connectStart;
        }
      } catch (e) {
        return card(s, errorNode(e));
      }
      const st = summarize(ttfb);
      return card(
        s,
        h("div", { class: "big" }, fmt(st.p50), h("small", {}, "ms respuesta")),
        h("p", { class: "caption" }, "mediana hasta el primer byte, por HTTPS"),
        kv([
          ["Conexión TCP + TLS", s.connectMs === undefined ? "reutilizada (recarga para medirla)" : `${fmt(s.connectMs)} ms`],
          ["Respuesta mín / máx", `${fmt(st.min)} / ${fmt(st.max)} ms`],
          ["Muestras", st.n],
        ]),
      );
    }),
  );
  $("ping").replaceChildren(...cards);
  button.disabled = false;
}

// ── Medido desde los pods ───────────────────────────────────────────────────
interface Regional {
  servicio: string;
  desglose: Record<string, number>;
  total_ms: number;
}
interface Cross {
  desde: string;
  hacia: string;
  primera_ms: number;
  ida_y_vuelta_ms: { min: number; mediana: number; max: number };
}

async function runServer(path: "/regional" | "/cross"): Promise<void> {
  const cards = await Promise.all(
    sites.map(async (s) => {
      try {
        if (path === "/regional") {
          const r = await getJson<Regional>(unique(s.base, path));
          return card(
            s,
            h("div", { class: "big" }, fmt(r.desglose["tcp_connect_ms"]), h("small", {}, "ms conexión TCP")),
            h("p", { class: "caption" }, `desde el pod hasta ${r.servicio}`),
            kv([
              ["DNS", `${fmt(r.desglose["dns_ms"])} ms`],
              ["Conexión TCP", `${fmt(r.desglose["tcp_connect_ms"])} ms`],
              ["Handshake TLS", `${fmt(r.desglose["tls_handshake_ms"])} ms`],
              ["GetItem", `${fmt(r.desglose["dynamodb_getitem_ms"])} ms`],
              ["Total", `${fmt(r.total_ms)} ms`],
            ]),
          );
        }
        const c = await getJson<Cross>(unique(s.base, path));
        return card(
          s,
          h("div", { class: "big" }, fmt(c.ida_y_vuelta_ms.mediana), h("small", {}, "ms entre zonas")),
          h("p", { class: "caption" }, `pod de ${c.desde} → pod de ${c.hacia}, por la VPC`),
          kv([
            ["Primera (con conexión)", `${fmt(c.primera_ms)} ms`],
            ["Mín / máx", `${fmt(c.ida_y_vuelta_ms.min)} / ${fmt(c.ida_y_vuelta_ms.max)} ms`],
          ]),
        );
      } catch (e) {
        return card(s, errorNode(e));
      }
    }),
  );
  $("server").replaceChildren(...cards);
}

// ── Residencia de datos ─────────────────────────────────────────────────────
interface Evidence {
  pod: { nombre: string; nodo: string; zona: string };
  pvc: { nombre: string; storage_class: string };
  volumen: { id: string; zona: string; tipo: string; tamano_gib: number; cifrado: boolean; es_local_zone: boolean };
  snapshots: Array<{ id: string; estado: string; almacenado_en: string }>;
  registros: number;
  veredicto: string;
}

async function renderEvidence(): Promise<void> {
  const cards = await Promise.all(
    sites.map(async (s) => {
      try {
        const e = await getJson<Evidence>(unique(s.base, "/data/evidence"));
        const snap = e.snapshots[0];
        return card(
          s,
          kv([
            ["Zona del pod", e.pod.zona],
            ["Zona del volumen (EC2)", e.volumen.zona],
            ["ID del volumen", e.volumen.id],
            ["Volumen", `${e.volumen.tipo} · ${e.volumen.tamano_gib} GiB · ${e.volumen.cifrado ? "cifrado" : "sin cifrar"}`],
            ["StorageClass", e.pvc.storage_class],
            ["Registros", e.registros],
            ["Snapshot", snap ? `${snap.id} (${snap.estado})` : "ninguno todavía"],
            ["Snapshot guardado en", snap ? snap.almacenado_en : "—"],
          ]),
          h("p", { class: `verdict ${e.volumen.es_local_zone ? "local" : "regional"}` }, e.veredicto),
        );
      } catch (e) {
        return card(s, errorNode(e));
      }
    }),
  );
  $("evidence").replaceChildren(...cards);
}

async function writeRecord(site: Site): Promise<void> {
  const input = $<HTMLInputElement>("texto");
  const out = $("write-result");
  if (!input.reportValidity()) return;
  try {
    const r = await getJson<{ registro: { id: string }; fsync_ms: number }>(`${site.base}/data/records`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ texto: input.value }),
    });
    out.className = "result";
    out.textContent = `Registro ${r.registro.id} escrito en ${site.label} (fsync en ${fmt(r.fsync_ms)} ms).`;
    input.value = "";
  } catch (e) {
    out.className = "result err";
    out.textContent = `No se pudo escribir en ${site.label}: ${e instanceof Error ? e.message : String(e)}`;
  }
  await renderEvidence();
}

// ── Arranque ────────────────────────────────────────────────────────────────
async function boot(): Promise<void> {
  const cfg = await getJson<Config>("/config");
  const entries = Object.entries(cfg.sites);
  const list: Array<[string, string]> = entries.length > 0 ? entries : [[cfg.site, location.origin]];
  sites = list.map(([key, base]) => ({
    key,
    base: base.replace(/\/$/, ""),
    label: META[key]?.label ?? key,
    color: META[key]?.color ?? "#c9d2ee",
    samples: [],
    errors: 0,
  }));

  // El primer contacto con cada sitio abre la conexión: de ahí sale el tiempo TCP + TLS.
  await Promise.all(
    sites.map(async (s) => {
      const url = unique(s.base, "/whoami");
      try {
        s.who = await getJson<WhoAmI>(url);
        const t = timing(url);
        if (t && t.connectEnd - t.connectStart > 0) s.connectMs = t.connectEnd - t.connectStart;
      } catch {
        /* el sitio se muestra igual; sus mediciones contarán errores */
      }
    }),
  );

  const me = sites.find((s) => s.key === cfg.site);
  $("served").textContent = `Esta página la sirvió ${me?.label ?? cfg.site}${me?.who ? ` (${me.who.zone})` : ""}`;

  $("write-buttons").replaceChildren(
    ...sites.map((s) => {
      const b = h("button", { type: "button" }, `Escribir en ${s.label}`);
      b.addEventListener("click", () => void writeRecord(s));
      return b;
    }),
  );

  renderLatency();
  void renderEvidence();
}

$("run-form").addEventListener("submit", (e) => void runLatency(e));
$("write-form").addEventListener("submit", (e) => e.preventDefault());
$("ping-run").addEventListener("click", () => void runPing());
$("regional-run").addEventListener("click", () => void runServer("/regional"));
$("cross-run").addEventListener("click", () => void runServer("/cross"));
window.addEventListener("resize", scheduleRender);

boot().catch((e: unknown) => {
  $("served").textContent = `No pude cargar la configuración: ${e instanceof Error ? e.message : String(e)}`;
});
