import { percentile } from "./stats";

export interface Series {
  label: string;
  color: string;
  samples: number[];
}

const BINS = 40;

/** Histograma compartido: mismo eje de milisegundos para todos los sitios. */
export function drawHistogram(canvas: HTMLCanvasElement, series: Series[]): void {
  const dpr = window.devicePixelRatio || 1;
  const w = canvas.clientWidth;
  const hgt = canvas.clientHeight;
  if (canvas.width !== Math.round(w * dpr)) canvas.width = Math.round(w * dpr);
  if (canvas.height !== Math.round(hgt * dpr)) canvas.height = Math.round(hgt * dpr);
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, hgt);

  const pad = { l: 12, r: 12, t: 26, b: 30 };
  const plotW = w - pad.l - pad.r;
  const plotH = hgt - pad.t - pad.b;
  ctx.font = "13px ui-sans-serif, system-ui, sans-serif";
  ctx.textBaseline = "middle";

  // Leyenda con texto: el color nunca es la única pista.
  let lx = pad.l;
  for (const s of series) {
    ctx.fillStyle = s.color;
    ctx.fillRect(lx, 8, 14, 10);
    ctx.fillStyle = "#f2f5fb";
    ctx.fillText(s.label, lx + 20, 13);
    lx += ctx.measureText(s.label).width + 44;
  }

  const active = series.filter((s) => s.samples.length > 0);
  if (active.length === 0) {
    ctx.fillStyle = "#a9b4d0";
    ctx.fillText("Pulsa «Lanzar» para empezar a medir", pad.l, pad.t + plotH / 2);
    return;
  }

  // El eje llega hasta el p99 más alto (+15 %); lo que pase de ahí cae en la última barra.
  const p99s = active.map((s) => percentile([...s.samples].sort((a, b) => a - b), 99));
  const maxX = Math.max(10, Math.max(...p99s) * 1.15);
  const binW = maxX / BINS;
  const counts = active.map((s) => {
    const c = new Array<number>(BINS).fill(0);
    for (const v of s.samples) {
      const i = Math.min(BINS - 1, Math.floor(v / binW));
      c[i] = (c[i] ?? 0) + 1;
    }
    return c;
  });
  const maxY = Math.max(1, ...counts.flat());

  ctx.strokeStyle = "#2a3557";
  ctx.beginPath();
  ctx.moveTo(pad.l, pad.t + plotH + 0.5);
  ctx.lineTo(pad.l + plotW, pad.t + plotH + 0.5);
  ctx.stroke();

  const slot = plotW / BINS;
  const barW = Math.max(1, (slot - 2) / active.length);
  active.forEach((s, si) => {
    ctx.fillStyle = s.color;
    counts[si]?.forEach((c, i) => {
      if (c === 0) return;
      const bh = Math.max(2, (c / maxY) * plotH);
      ctx.fillRect(pad.l + i * slot + 1 + si * barW, pad.t + plotH - bh, barW, bh);
    });
  });

  ctx.fillStyle = "#a9b4d0";
  ctx.textAlign = "center";
  for (let t = 0; t <= 4; t++) {
    const x = pad.l + (plotW * t) / 4;
    const label = `${((maxX * t) / 4).toFixed(maxX < 40 ? 1 : 0)}${t === 4 ? "+ ms" : ""}`;
    ctx.textAlign = t === 0 ? "left" : t === 4 ? "right" : "center";
    ctx.fillText(label, x, pad.t + plotH + 15);
  }
  ctx.textAlign = "left";
}
