// Set the font asset path before the upstream component loads.
window.EXCALIDRAW_ASSET_PATH = new URL("../", import.meta.url).href;
import("./editor.jsx").catch(() => {
  document.getElementById("root").textContent = "The editor could not load. Try reloading this page. If this started after an editor update, choose Roll Back in Excalidraw Local's Server panel.";
});
