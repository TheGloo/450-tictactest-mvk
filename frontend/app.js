// Embeds the web console and shows both versions. The URL of the web console comes
// from config.js (window.TICTACTEST_CONFIG), never from this file.
const config = window.TICTACTEST_CONFIG;

document.getElementById("terminal").src = config.webConsoleUrl;

// Which environment? The same artifact runs everywhere; only config.js of an environment
// sets `environment` (staging), prod leaves it null and shows nothing.
if (config.environment) {
  const banner = document.getElementById("environment");
  banner.textContent = config.environment.toUpperCase();
  banner.hidden = false;
  document.title = `[${config.environment.toUpperCase()}] ${document.title}`;
}

// Shows the version read from `url`. Returns "ok", "error" (the server answered, but not
// with a version) or "unreachable" (no answer at all, or none within the timeout).
async function show(elementId, url, read) {
  const element = document.getElementById(elementId);
  let response;
  try {
    // a stopped instance does not refuse the connection, it just never answers
    response = await fetch(url, { cache: "no-store", signal: AbortSignal.timeout(8000) });
  } catch (error) {
    element.textContent = "unbekannt";
    console.warn(`version from ${url}:`, error);
    return "unreachable";
  }
  try {
    if (!response.ok) throw new Error(response.status);
    element.textContent = await read(response);
    return "ok";
  } catch (error) {
    element.textContent = "unbekannt";
    console.warn(`version from ${url}:`, error);
    return "error";
  }
}

// frontend: version.json is part of the release archive
show("frontend-version", "version.json", async (r) => (await r.json()).version);
// backend: the web console answers /version with the version of the running jar
show("backend-version", new URL("version", config.webConsoleUrl), async (r) => (await r.text()).trim())
  .then((result) => {
    if (result !== "unreachable") return;
    // AWS Learner Lab: the EC2 instance only runs during a lab session, S3 always.
    // Instead of an empty terminal, say why and how to get it back.
    document.getElementById("backend-version").textContent = "offline";
    document.getElementById("terminal").hidden = true;
    document.getElementById("backend-offline").hidden = false;
  });
