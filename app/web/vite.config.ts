import { defineConfig } from "vite";

// En desarrollo, el API corre aparte: `uv run uvicorn eks2600.main:app --port 8080`.
const api = ["/config", "/whoami", "/ping", "/local", "/regional", "/cross", "/data", "/metrics"];

export default defineConfig({
  server: { proxy: Object.fromEntries(api.map((p) => [p, "http://127.0.0.1:8080"])) },
  build: { target: "es2023" },
});
