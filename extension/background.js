// Passes messages from Moodle pages to TAUdo on this Mac (BrowserHost.swift), and the button's clicks to the page.
// Nothing goes anywhere else.

browser.runtime.onMessage.addListener(async message => {
  let ok = false, connected = true;
  try { ok = (await browser.runtime.sendNativeMessage("io.github.tombleher.taudo", message)).ok; }
  catch (e) { connected = false; }
  // TAUdo hasn't been connected (or was removed): say so on the button instead of failing silently.
  browser.action.setBadgeText({text: connected ? "" : "!"});
  browser.action.setTitle({title: connected ? null : browser.i18n.getMessage("setup")});
  return ok;
});

browser.action.onClicked.addListener(tab =>
  browser.tabs.sendMessage(tab.id, "click").catch(() => browser.tabs.create({url: "https://moodle.tau.ac.il/my/"})));
