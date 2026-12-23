// Glass Chat shows ChatGPT in a WKWebView, so the tests run in WebKit.
const { defineConfig, devices } = require('@playwright/test');

module.exports = defineConfig({
  testDir: '.',
  timeout: 20000,
  fullyParallel: true,
  retries: 1, // a page load can stall once when the machine is busy
  reporter: [['list']],
  projects: [{ name: 'webkit', use: { ...devices['Desktop Safari'] } }],
});
