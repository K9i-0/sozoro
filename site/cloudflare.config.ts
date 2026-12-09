import { bindings, defineConfig } from "cf/config";

export default defineConfig({
	worker: {
		name: "ccpocket-site",
		compatibilityDate: "2026-11-27",
		compatibilityFlags: [
			"nodejs_compat",
		],
		entrypoint: "src/index.ts",
		workersDev: true,
		observability: {
			enabled: true,
			logs: {
				headSamplingRate: 1,
			},
		},
		assets: {
			htmlHandling: "auto-trailing-slash",
			runWorkerFirst: true,
		},
		domains: [
			"sozoro.k9i.app",
			"ccpocket.k9i.app",
		],
		env: {
			ASSETS: bindings.assets(),
		},
	},
});
