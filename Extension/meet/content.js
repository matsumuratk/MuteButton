// Reads and operates the Meet mic toggle in this tab. A tab is "in call" only when the leave-call
// button exists, which excludes the pre-join and post-call screens.
if (!window.__muteButtonMeet) {
  window.__muteButtonMeet = true;

  const LEAVE = /leave call|通話から退出/i;
  const MIC = /microphone|マイク/i;
  const TURN_ON = /turn on microphone|マイクをオンにする|unmute/i;
  const TURN_OFF = /turn off microphone|マイクをオフにする|mute/i;

  const label = (el) => el.getAttribute("aria-label") || el.getAttribute("data-tooltip") || "";

  function leaveButton() {
    return [...document.querySelectorAll("button[aria-label]")].find((b) => LEAVE.test(label(b)));
  }

  function micButton() {
    const marked = [...document.querySelectorAll("[data-is-muted]")].filter((el) => MIC.test(label(el)));
    if (marked.length) return marked[0];
    return [...document.querySelectorAll("button[aria-label]")].find((b) => MIC.test(label(b))) || null;
  }

  function micState(button) {
    if (!button) return null;
    const flag = button.getAttribute("data-is-muted");
    if (flag === "true") return true;
    if (flag === "false") return false;
    const text = label(button);
    if (TURN_ON.test(text)) return true;
    if (TURN_OFF.test(text)) return false;
    return null;
  }

  // A new session id each time this tab joins a call (or moves to another meeting URL), so an
  // operation aimed at one meeting is never applied to the next one in the same tab.
  let session = null;
  let sessionPath = null;
  function track() {
    const inCall = !!(leaveButton() && micButton());
    if (!inCall) {
      session = null;
    } else if (!session || sessionPath !== location.pathname) {
      session = crypto.randomUUID();
      sessionPath = location.pathname;
    }
    return inCall;
  }
  setInterval(track, 300);

  function read(expectedSession) {
    const inCall = track() && (!expectedSession || expectedSession === session);
    return { inCall, session: inCall ? session : null, muted: micState(micButton()), title: document.title };
  }

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    const state = read(msg.session);
    if (msg.type === "read") {
      sendResponse(state);
    } else if (msg.type === "set") {
      if (!state.inCall || !msg.session) {
        sendResponse({ ...state, ok: false, error: "not-in-call" });
      } else if (!(Date.now() <= msg.expiresAt)) {
        sendResponse({ ...state, ok: false, error: "expired" });
      } else if (state.muted === null) {
        sendResponse({ ...state, ok: false, error: "state-unknown" });
      } else {
        // Click only when the state differs; the app confirms the result by reading again.
        if (state.muted !== msg.muted) micButton().click();
        sendResponse({ ...state, ok: true });
      }
    }
  });
}
