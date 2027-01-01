import { expect, test } from "bun:test";
import { landingPage } from "../../src/landing.ts";

test("landing links honor the configured app and escape page metadata", () => {
  const html = landingPage({
    appScheme: "custom-links",
    appStoreId: "123456789",
    publicUrl: 'https://links.example.com/\"><script>alert(1)</script>',
  });
  expect(html).toContain('href="custom-links://inbox"');
  expect(html).toContain('href="https://apps.apple.com/app/id123456789"');
  expect(html).toContain('content="app-id=123456789, app-argument=custom-links://inbox"');
  expect(html).toContain("https://links.example.com/&#34;&#62;&#60;script&#62;");
  expect(html).not.toContain("<script>");
});

test("the landing page introduces the cross-app inbox without a public beta link", () => {
  const html = landingPage({ appScheme: "sharedlinks", appStoreId: "", publicUrl: "https://links.example.com" });
  expect(html).toContain("<title>Links — Every app, one inbox</title>");
  expect(html).toContain('id="headline">Every app,<br><em>one inbox.</em>');
  expect(html).toContain("A recipe in Safari, an article on Reddit, a video on TikTok.");
  expect(html).toContain('property="og:description" content="Share links from any app to one inbox with friends.');
  expect(html).not.toContain("apps.apple.com");
  expect(html).not.toContain("testflight.apple.com");
});
