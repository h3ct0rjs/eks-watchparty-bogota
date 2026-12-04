// Prueba de carga contra los dos sitios a la vez. Uso: make loadtest
import http from "k6/http";
import { check } from "k6";
import { Trend, Rate } from "k6/metrics";

const SITES = { bogota: __ENV.URL_BOG, virginia: __ENV.URL_IAD };
const PATH = __ENV.ENDPOINT || "/ping";
const VUS = Number(__ENV.VUS || 10);
const DURATION = __ENV.DURATION || "30s";
const OUT = __ENV.REPORT_DIR || "reports";

const latency = { bogota: new Trend("latencia_bogota", true), virginia: new Trend("latencia_virginia", true) };
const errors = { bogota: new Rate("errores_bogota"), virginia: new Rate("errores_virginia") };

const scenario = (site) => ({ executor: "constant-vus", vus: VUS, duration: DURATION, env: { SITE: site }, tags: { site } });

export const options = {
  scenarios: { bogota: scenario("bogota"), virginia: scenario("virginia") },
  summaryTrendStats: ["min", "med", "p(95)", "p(99)", "max"],
};

export default function () {
  const site = __ENV.SITE;
  const res = http.get(`${SITES[site]}${PATH}`);
  latency[site].add(res.timings.duration); // sin DNS ni conexión: solo ida y vuelta
  errors[site].add(!check(res, { "status 200": (r) => r.status === 200 }));
}

const f = (v) => (v === undefined ? "—" : v.toFixed(2));

export function handleSummary(data) {
  const rows = Object.keys(SITES).map((site) => {
    const v = data.metrics[`latencia_${site}`]?.values ?? {};
    const e = data.metrics[`errores_${site}`]?.values?.rate ?? 0;
    return { site, url: SITES[site], min: v.min, p50: v.med, p95: v["p(95)"], p99: v["p(99)"], max: v.max, errores: e };
  });
  const md = [
    `# Prueba de carga: ${PATH}`,
    "",
    `- Fecha: ${new Date().toISOString()}`,
    `- Carga: ${VUS} usuarios virtuales por sitio durante ${DURATION}, ambos sitios en paralelo`,
    `- Peticiones totales: ${data.metrics.http_reqs?.values?.count ?? 0}`,
    "- Tiempos en ms (http_req_duration: sin DNS ni establecimiento de conexión)",
    "",
    "| Sitio | URL | mín | p50 | p95 | p99 | máx | errores |",
    "|---|---|---:|---:|---:|---:|---:|---:|",
    ...rows.map((r) => `| ${r.site} | ${r.url} | ${f(r.min)} | ${f(r.p50)} | **${f(r.p95)}** | **${f(r.p99)}** | ${f(r.max)} | ${(r.errores * 100).toFixed(2)} % |`),
    "",
  ].join("\n");
  return {
    stdout: `\n${md}\n`,
    [`${OUT}/loadtest.md`]: md,
    [`${OUT}/loadtest.json`]: JSON.stringify({ endpoint: PATH, vus: VUS, duration: DURATION, sitios: rows }, null, 2),
  };
}
