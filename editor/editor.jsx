import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { Excalidraw } from "@excalidraw/excalidraw";
import "@excalidraw/excalidraw/index.css";
import "./editor.css";

const requestedID = new URLSearchParams(location.search).get("diagram");

// Keeps the save bar usable and explains recovery if the upstream editor throws.
class EditorBoundary extends React.Component {
  state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  render() {
    return this.state.failed
      ? <p className="editor-error" role="alert">The editor stopped working. {"If this started after an editor update, choose Roll Back in Excalidraw Local's Server panel."}</p>
      : this.props.children;
  }
}

async function api(path, options) {
  const response = await fetch(path, options);
  const data = await response.json();
  if (!response.ok) throw new Error(data.error ?? "The request failed.");
  return data;
}

function App() {
  const [title, setTitle] = useState("Untitled diagram");
  const [record, setRecord] = useState(null);
  const [loading, setLoading] = useState(Boolean(requestedID));
  const [loaded, setLoaded] = useState(!requestedID);
  const [message, setMessage] = useState("");
  const [saving, setSaving] = useState(false);
  const [ready, setReady] = useState(false);
  const [theme, setTheme] = useState(() => matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
  const editor = useRef(null);

  useEffect(() => {
    const media = matchMedia("(prefers-color-scheme: dark)");
    const changed = () => setTheme(media.matches ? "dark" : "light");
    media.addEventListener("change", changed);
    return () => media.removeEventListener("change", changed);
  }, []);

  useEffect(() => {
    if (!requestedID) return;
    api("/api/diagrams/" + encodeURIComponent(requestedID))
      .then((result) => {
        setRecord(result);
        setTitle(result.title);
        setLoaded(true);
      })
      .catch((error) => setMessage(error.message))
      .finally(() => setLoading(false));
  }, []);

  async function save(event, asCopy = false) {
    event.preventDefault();
    if (!editor.current || saving) return;
    setSaving(true);
    setMessage("");
    try {
      const { viewBackgroundColor, gridSize, gridStep, gridModeEnabled } = editor.current.getAppState();
      const saved = await api("/api/diagrams", {
        method: "POST",
        headers: { "Content-Type": "application/json", "X-Excalidraw-Local": "editor" },
        body: JSON.stringify({
          title,
          id: asCopy ? undefined : record?.id,
          revision: asCopy ? undefined : record?.revision,
          scene: {
            type: "excalidraw",
            version: 2,
            elements: editor.current.getSceneElements(),
            appState: { viewBackgroundColor, gridSize, gridStep, gridModeEnabled },
            files: editor.current.getFiles()
          }
        })
      });
      setRecord(saved);
      setTitle(saved.title);
      const url = new URL(location.href);
      url.searchParams.set("diagram", saved.id);
      history.replaceState(null, "", url);
      setMessage("Saved to the local library.");
    } catch (error) {
      setMessage(error.message);
    } finally {
      setSaving(false);
    }
  }

  return (
    <main>
      <form className="scene-bar" onSubmit={save}>
        <a className="brand" href="/">Excalidraw Local</a>
        <label className="visually-hidden" htmlFor="scene-title">Diagram title</label>
        <input id="scene-title" value={title} maxLength={100} onChange={(event) => setTitle(event.target.value)}
          disabled={loading || !loaded} required />
        <button type="submit" disabled={!ready || saving}>{saving ? "Saving…" : "Save to Library"}</button>
        {record && <button type="button" className="secondary" disabled={!ready || saving}
          onClick={(event) => save(event, true)}>Save a Copy</button>}
        <span className="message" role="status">{message}</span>
      </form>
      <section className="canvas" aria-label="Diagram editor">
        {loaded && <EditorBoundary><Excalidraw
          theme={theme}
          initialData={record ? { ...record.scene, scrollToContent: true } : undefined}
          excalidrawAPI={(instance) => { editor.current = instance; setReady(true); }}
          UIOptions={{ canvasActions: { export: { saveFileToDisk: true } } }}
        /></EditorBoundary>}
      </section>
    </main>
  );
}

const root = document.getElementById("root");
root.removeAttribute("role");
createRoot(root).render(<App />);
