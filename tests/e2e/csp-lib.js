/* CSP 測試共用（2026/12/05 程式碼審查 資安-2）：讀 netlify.toml 的 CSP，加到每個頁面回應，收集瀏覽器擋下的項目。 */
import { readFileSync } from 'node:fs';
export const CSP = readFileSync('netlify.toml', 'utf8').match(/Content-Security-Policy = "([^"]+)"/)[1]
  /* 本機開發伺服器的即時更新用 ws://localhost，正式網站沒有 */
  .replace("connect-src 'self'", "connect-src 'self' ws://localhost:* ws://127.0.0.1:*");

export async function withCsp(page){
  const blocked = [];
  await page.route('**/*', async route => {
    if (route.request().resourceType() !== 'document') return route.continue();
    const r = await route.fetch();
    await route.fulfill({ response: r, headers: { ...r.headers(), 'content-security-policy': CSP } });
  });
  await page.addInitScript(() => {
    document.addEventListener('securitypolicyviolation', e => {
      (window.__csp = window.__csp || []).push(`${e.violatedDirective} ${e.blockedURI}`);
    });
  });
  page.on('console', m => { if (/Content Security Policy/i.test(m.text())) blocked.push(m.text().slice(0, 160)); });
  return async () => [...blocked, ...await page.evaluate(() => window.__csp || []).catch(() => [])];
}
