import { useEffect, useRef, useState } from "react";
import { supabase } from "../../lib/supabase";
import SButton from "../../components/common/SButton";
import { B } from "../../theme";

const MiB = 1024 * 1024;
const fallback = <a href="tel:4048614594">Call (404) 861-4594 for help or other formats.</a>;

export function PhotoPicker({ files, change }: { files: File[]; change: (files: File[]) => void }) {
  const [error, setError] = useState("");
  function add(batch: File[]) {
    const all = files.concat(batch);
    if (all.length > 10 || all.reduce((sum, f) => sum + f.size, 0) > 12 * MiB) {
      return setError("Selection unchanged. Choose fewer or smaller photos.");
    }
    if (batch.some(f => !f.size || f.size > 4 * MiB || !/\.(png|jpe?g)$/i.test(f.name)
      || f.name.length > 120 || /[\\/\x00-\x1f\x7f]|^\s*\.|\.\./.test(f.name))) {
      return setError("Selection unchanged. Check each file's name, format and size.");
    }
    setError("");
    change(all);
  }
  return <div style={{ marginBottom: 16, lineHeight: 1.6, fontSize: ".9rem" }}>
    <label>Choose up to 10 JPG or PNG photos (4 MiB each, 12 MiB total).
      <input type="file" multiple accept=".jpg,.jpeg,.png" style={{ display: "block", maxWidth: "100%" }}
        onChange={e => { add(Array.from(e.target.files ?? [])); e.target.value = ""; }} />
    </label>
    <p>Use images up to 25 megapixels and 16,384 pixels per side. Photos upload after you submit your estimate decision. {fallback}</p>
    {error && <p role="alert">{error}</p>}
    {files.map((file, i) => <div key={i} style={{ overflowWrap: "anywhere" }}>
      {file.name} (selected) <SButton sm v="outlineDark" onClick={() => {
        change(files.filter((_, j) => j !== i));
        setError("");
      }}>Remove</SButton>
    </div>)}
  </div>;
}

async function encode(file: File) {
  const image = await createImageBitmap(file);
  const tooLarge = image.width * image.height > 25000000 || Math.max(image.width, image.height) > 16384;
  image.close();
  if (tooLarge) throw new Error("Image too large");
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = reject;
    reader.onload = () => resolve(String(reader.result).split(",")[1]);
    reader.readAsDataURL(file);
  });
}

type Status = "Waiting" | "Uploading" | "Saved" | "Upload unconfirmed" | "Removing" | "Removal unconfirmed" | "Removed";
type Props = { files: File[]; estimateId: string; token: string; onDone: () => void };

export function PhotoTransfers({ files, estimateId, token, onDone }: Props) {
  const [items] = useState(() => files.map(file => ({ file, id: crypto.randomUUID() })));
  const [states, setStates] = useState<Status[]>(() => files.map(() => "Waiting"));
  const [busy, setBusy] = useState(false);
  const paused = useRef(false);
  const running = useRef(false);
  const active = useRef(true);
  function mark(index: number, status: Status) {
    setStates(old => old.map((value, i) => index === i ? status : value));
  }
  async function transfer(indices: number[], remove = false) {
    if (running.current) return;
    running.current = true;
    paused.current = false;
    setBusy(true);
    for (const i of indices) {
      if (paused.current) break;
      const { file, id } = items[i];
      const args = { p_estimate_id: estimateId, p_token: token, p_request_id: id };
      mark(i, remove ? "Removing" : "Uploading");
      try {
        const request = remove ? supabase.rpc("remove_estimate_photo", args)
          : supabase.rpc("save_estimate_photo", { ...args, p_name: file.name, p_base64: await encode(file) });
        if (!active.current) break;
        const { data, error } = await request.abortSignal(AbortSignal.timeout(60000));
        if (error || data !== true) throw new Error();
        mark(i, remove ? "Removed" : "Saved");
      } catch {
        mark(i, remove ? "Removal unconfirmed" : "Upload unconfirmed");
      }
    }
    running.current = false;
    setBusy(false);
  }
  useEffect(() => {
    active.current = true;
    const timer = setTimeout(() => void transfer(items.map((_, i) => i)), 0);
    return () => { clearTimeout(timer); active.current = false; paused.current = true; };
  }, []);

  const pending = states.flatMap((state, i) => state === "Waiting" || state === "Upload unconfirmed" ? [i] : []);
  return <section style={{ maxWidth: 640, margin: "40px auto", padding: 20, color: B.dark, lineHeight: 1.6 }}>
    <h2>Estimate saved</h2>
    <p>Keep this page open to finish. You can retry or remove photos here for 30 minutes after submission.
      Only photos marked Saved are confirmed. Allow up to 25 megapixels per image.</p>
    <ul aria-live="polite">{items.map(({ file, id }, i) => <li key={id} style={{ overflowWrap: "anywhere", margin: 8 }}>
      {file.name} — {states[i]}{" "}
      {!busy && states[i] !== "Removed" && <SButton sm v="outlineDark" onClick={() => transfer([i], true)}>
        {states[i] === "Removal unconfirmed" ? "Retry removal" : "Remove"}
      </SButton>}
    </li>)}</ul>
    {busy ? <SButton onClick={() => { paused.current = true; }}>Stop after current photo</SButton> : <>
      {pending.length > 0 && <SButton onClick={() => transfer(pending)}>Retry pending photos</SButton>}
      {states.some(s => s.includes("unconfirmed")) && <p role="alert">Check the file and your connection.
        An unconfirmed request may have reached us. {fallback}</p>}
      <SButton v="green" onClick={onDone}>{pending.length ? "Continue without retrying" : "Continue"}</SButton>
    </>}
  </section>;
}
