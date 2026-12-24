// Playwright config for e2e-official.sh: Grafana's own projects, with settings for a server running under
// emulation, a browser that is already installed, and a server name that only exists here.
import { defineConfig } from '@playwright/test';
import dns from 'node:dns';

import upstream from './playwright.config';

const HOST = 'grafana.e2e';
const lookup = dns.promises.lookup as (host: string, ...options: unknown[]) => Promise<unknown>;
Object.assign(dns.promises, {
  lookup: (host: string, ...options: unknown[]) => lookup(host === HOST ? '127.0.0.1' : host, ...options),
});

export default defineConfig({
  ...upstream,
  timeout: 90_000,
  expect: { timeout: 20_000 },
  retries: 2,
  workers: Number(process.env.WORKERS ?? 4),
  // Tests a component bundle in a blank page, not the server.
  testIgnore: '**/text-sandbox.spec.ts',
  outputDir: `${process.env.RESULTS}/artifacts`,
  reporter: [['list'], ['json', { outputFile: `${process.env.RESULTS}/results.json` }]],
  use: {
    ...upstream.use,
    launchOptions: {
      executablePath: process.env.PW_EXE || undefined,
      args: [`--host-resolver-rules=MAP ${HOST} 127.0.0.1`],
    },
  },
});
