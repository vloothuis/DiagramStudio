// Diagram Studio live view. The Tin Can gateway serves this bundle on the
// share's own origin; the share link is in the page fragment. The page asks
// the Mac for the diagram, then follows its updates.
//
// The SVG is shown as an image (from a blob URL), so scripts and external
// resources in it never load.
import { openFromLocation } from "/_tincan/tincan.js";

const title = document.getElementById("title");
const status = document.getElementById("status");
const figure = document.getElementById("diagram");
const image = document.getElementById("image");
const empty = document.getElementById("empty");
const pinForm = document.getElementById("pin");
const pinInput = document.getElementById("pin-input");
const pinLabel = document.getElementById("pin-label");

let shown = { revision: -1, url: null };

function setStatus(text, kind = "") {
  status.textContent = text;
  status.className = kind;
}

function show(snapshot) {
  if (!snapshot || typeof snapshot.svg !== "string") return;
  // The first call and the first update can bring the same or an older revision.
  if (snapshot.revision <= shown.revision) return;
  const name = snapshot.title || "Untitled diagram";
  title.textContent = name;
  document.title = `${name} · Diagram Studio live view`;
  if (shown.url) URL.revokeObjectURL(shown.url);
  shown = { revision: snapshot.revision, url: null };
  if (!snapshot.svg.trim()) {
    figure.hidden = true;
    empty.hidden = false;
  } else {
    shown.url = URL.createObjectURL(new Blob([snapshot.svg], { type: "image/svg+xml" }));
    image.src = shown.url;
    image.alt = `Diagram: ${name}`;
    figure.hidden = false;
    empty.hidden = true;
  }
  window.liveView = { title: name, revision: snapshot.revision, svgLength: snapshot.svg.length };
}

image.addEventListener("click", () => image.classList.toggle("actual"));

function askPin(retry) {
  pinLabel.textContent = retry ? "That PIN is not right. Try again." : "This diagram needs a PIN.";
  pinForm.hidden = false;
  pinInput.value = "";
  pinInput.focus();
  setStatus("Waiting for the PIN");
  return new Promise((resolve) => {
    pinForm.onsubmit = (event) => {
      event.preventDefault();
      pinForm.hidden = true;
      setStatus("Connecting…");
      resolve(pinInput.value);
    };
  });
}

const MESSAGES = {
  revoked: "The sharer stopped sharing this diagram.",
  expired: "This link has expired.",
  not_found: "This link does not exist.",
  pin_locked: "This link is locked after too many wrong PINs.",
  connect_failed: "The sharer's Mac cannot be reached. Diagram Studio may be closed, or the Mac may be offline.",
  invalid_link: "This link is incomplete. Open it again from the message it came in.",
};

function ended(text) {
  figure.classList.add("stale");
  setStatus(text, "ended");
  if (window.liveView) window.liveView.ended = text;
  else window.liveView = { ended: text };
}

async function follow(viewer) {
  for await (const snapshot of viewer.subscribeJson("updates", {
    onLag: () => viewer.callJson("diagram").then(show, () => {}),
  })) {
    show(snapshot);
  }
}

try {
  const viewer = await openFromLocation({ askPin });
  setStatus("Live", "live");
  // Subscribe before the first call, so no change falls between them.
  const following = follow(viewer).catch(() => {});
  show(await viewer.callJson("diagram"));
  const { accessEnded } = await viewer.closed;
  await following;
  ended(accessEnded ? MESSAGES.revoked : "The connection to the sharer's Mac ended. Reload the page to try again.");
} catch (error) {
  ended(MESSAGES[error.code] ?? `The diagram could not be opened: ${error.message}`);
}
