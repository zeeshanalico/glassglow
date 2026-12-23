// Glass Chat shows ChatGPT in a WKWebView, so the tests run in WebKit.
const { defineConfig, devices } = require('@playwright/test');

module.exports = defineConfig({
  testDir: '.',
  timeout: 20000,
  fullyParallel: true,
  reporter: [['list']],
  projects: [{ name: 'webkit', use: { ...devices['Desktop Safari'] } }],
});
