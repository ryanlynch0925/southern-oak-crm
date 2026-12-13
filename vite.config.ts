import { resolve } from "node:path";
import { defineConfig, loadEnv } from "vite";
import react from "@vitejs/plugin-react";
import { deploymentConfig, finishSite, privateHtml } from "./scripts/deployment.mjs";

export default defineConfig(({ mode }) => {
  // Hosted builds must never fall back to a developer's .env.local.
  const managed = mode === "staging" || mode === "release";
  const env = managed ? process.env : loadEnv(mode, process.cwd(), ["VITE_", "APP_BASE_PATH"]);
  const { base, indexable } = deploymentConfig(mode, env);

  return {
    base,
    envDir: managed ? false : undefined,
    server: {
      fs: { deny: [".env", ".env.*", "*.{crt,pem,key,dump}", "**/.git/**", "**/Codex Prompts/**"] },
    },
    plugins: [
      react(),
      {
        name: "static-review-pages",
        transformIndexHtml(html) {
          return indexable ? html : privateHtml(html);
        },
        writeBundle: {
          order: "post",
          handler(options) {
            if (!options.dir) throw new Error("A static output directory is required.");
            finishSite(resolve(options.dir), base);
          },
        },
      },
    ],
  };
});
