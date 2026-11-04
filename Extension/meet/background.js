// Bridges MuteButton (via the native host) and the content script in each Meet tab.
const HOST = "com.mutebutton.meet";
const MEET = "https://meet.google.com/*";
let port = null;

function browserName() {
  const brands = (navigator.userAgentData && navigator.userAgentData.brands) || [];
  return brands.some((b) => /Edge/i.test(b.brand)) ? "edge" : "chrome";
}

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (e) {
    port = null;
    return;
  }
  port.onMessage.addListener((msg) => {
    handle(msg).then((reply) => port && port.postMessage({ id: msg.id, ...reply }));
  });
  port.onDisconnect.addListener(() => {
    port = null;
    setTimeout(connect, 5000);
  });
  port.postMessage({ type: "hello", browser: browserName() });
}

// Only read-only messages may be retried. A "set" whose response was lost may already have clicked,
// so resending it could reverse the change.
async function toTab(tabId, message) {
  if (message.type === "set") return await chrome.tabs.sendMessage(tabId, message);
  try {
    return await chrome.tabs.sendMessage(tabId, message);
  } catch (e) {
    // Tabs opened before the extension was installed have no content script yet.
    await chrome.scripting.executeScript({ target: { tabId }, files: ["content.js"] });
    return await chrome.tabs.sendMessage(tabId, message);
  }
}

async function withTimeout(promise, ms) {
  return Promise.race([promise, new Promise((_, reject) => setTimeout(() => reject(new Error("timeout")), ms))]);
}

async function handle(msg) {
  try {
    if (msg.type === "probe") {
      const tabs = await chrome.tabs.query({ url: MEET });
      const focusedWindow = await chrome.windows.getLastFocused().catch(() => null);
      const results = await Promise.all(
        tabs.map(async (tab) => {
          try {
            const state = await withTimeout(toTab(tab.id, { type: "read" }), 800);
            return {
              tabId: tab.id,
              inCall: !!state.inCall,
              session: state.session,
              muted: state.muted,
              title: state.title,
              focused: !!(tab.active && focusedWindow && focusedWindow.focused && focusedWindow.id === tab.windowId),
            };
          } catch (e) {
            return { tabId: tab.id, inCall: false };
          }
        })
      );
      return { type: "result", tabs: results };
    }
    if (msg.type === "read" || msg.type === "set") {
      const tab = await chrome.tabs.get(msg.tabId).catch(() => null);
      if (!tab || !tab.url || !tab.url.startsWith("https://meet.google.com/")) return { error: "tab-gone" };
      // The content script re-checks the session and expiry itself, so a message delivered after this
      // timeout cannot act on a different meeting or after the app gave up.
      const message = { type: msg.type, session: msg.session, muted: msg.muted, expiresAt: msg.expiresAt };
      return await withTimeout(toTab(msg.tabId, message), 1000);
    }
    return { error: "unknown-type" };
  } catch (e) {
    return { error: String((e && e.message) || e) };
  }
}

chrome.alarms.create("keepalive", { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener(connect);
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
