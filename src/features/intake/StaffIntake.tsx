import { useEffect, useState } from "react";
import { supabase } from "../../lib/supabase";
import { canAccessEstimates, type AppRole } from "../admin/auth/roles";
import { Btn, Card } from "../admin/shared/AdminPrimitives";

type Inquiry = {
  id: string; name: string; phone: string; message: string;
  created_at: string; followed_up_at: string | null;
};
type Photo = { id: string; filename: string; size_bytes: number };

export function InquiryQueue({ role }: { role: AppRole | null }) {
  const [done, setDone] = useState(false);
  const [offset, setOffset] = useState(0);
  const [refresh, setRefresh] = useState(0);
  const [rows, setRows] = useState<Inquiry[] | null>(null);
  const [error, setError] = useState("");
  const [saving, setSaving] = useState(false);
  useEffect(() => {
    if (!canAccessEstimates(role)) return;
    let current = true;
    setError("");
    setRows(null);
    async function load() {
      const query = supabase.from("contact_inquiries").select("id,name,phone,message,created_at,followed_up_at");
      const filtered = done ? query.not("followed_up_at", "is", null) : query.is("followed_up_at", null);
      const { data, error } = await filtered.order("created_at", { ascending: false })
        .order("id").range(offset, offset + 20).abortSignal(AbortSignal.timeout(20000));
      if (error || !data) throw new Error();
      if (current) setRows(data);
    }
    load().catch(() => { if (current) setError("Unable to load inquiries. Refresh to retry."); });
    return () => { current = false; };
  }, [role, done, offset, refresh]);

  async function mark(id: string) {
    setSaving(true);
    try {
      const { data, error } = await supabase.rpc("mark_inquiry_followed_up", { p_id: id })
        .abortSignal(AbortSignal.timeout(20000));
      if (error || data !== true) throw new Error();
      setRefresh(v => v + 1);
    } catch {
      setError("Follow-up unconfirmed. Refresh to check.");
    } finally {
      setSaving(false);
    }
  }

  if (!canAccessEstimates(role)) return null;
  return <Card style={{ marginBottom: 16 }}>
    <h3>Contact inquiries · {done ? "Followed up" : "Open"}</h3>
    <p>Website messages appear here. No email notifications are sent.</p>
    <Btn sm onClick={() => { setDone(!done); setOffset(0); }}>{done ? "Show open" : "Show followed up"}</Btn>{" "}
    <Btn sm onClick={() => setRefresh(v => v + 1)}>Refresh</Btn>
    {error ? <p role="alert">{error}</p> : !rows ? <p>Loading...</p> : !rows.length && <p>No inquiries on this page.</p>}
    {rows?.slice(0, 20).map(row => <details key={row.id} style={{ overflowWrap: "anywhere", paddingTop: 8 }}>
      <summary style={{ cursor: "pointer" }}>{row.name} · {new Date(row.created_at).toLocaleString()}</summary>
      <a href={"tel:" + row.phone}>{row.phone}</a>
      <p style={{ whiteSpace: "pre-wrap" }}>{row.message}</p>
      {row.followed_up_at ? <>Followed up {new Date(row.followed_up_at).toLocaleString()}</>
        : <Btn sm disabled={saving} onClick={() => mark(row.id)}>Mark followed up</Btn>}
    </details>)}
    {offset > 0 && <Btn sm onClick={() => setOffset(offset - 20)}>Previous</Btn>}
    {rows && rows.length > 20 && <Btn sm onClick={() => setOffset(offset + 20)}>Next</Btn>}
  </Card>;
}

export function StaffPhotos({ role, estimateId }: { role: AppRole | null; estimateId?: string }) {
  const [photos, setPhotos] = useState<Photo[] | null>(null);
  const [refresh, setRefresh] = useState(0);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (!estimateId || !canAccessEstimates(role)) return;
    let current = true;
    setError("");
    setPhotos(null);
    async function load() {
      const { data, error } = await supabase.rpc("list_estimate_photos", { p_estimate_id: estimateId })
        .abortSignal(AbortSignal.timeout(20000));
      if (error || !Array.isArray(data)) throw new Error();
      if (current) setPhotos(data);
    }
    load().catch(() => { if (current) setError("Unable to load photos."); });
    return () => { current = false; };
  }, [estimateId, role, refresh]);

  async function download(photo: Photo) {
    setBusy(true);
    setError("");
    try {
      const { data, error } = await supabase.rpc("read_estimate_photo", {
        p_estimate_id: estimateId, p_id: photo.id,
      }).abortSignal(AbortSignal.timeout(60000));
      if (error || !data) throw new Error();
      const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
      if (bytes.length !== photo.size_bytes) throw new Error();
      const png = /\.png$/i.test(photo.filename);
      const blob = new Blob([bytes], { type: png ? "image/png" : "image/jpeg" });
      (await createImageBitmap(blob)).close();
      const link = document.createElement("a");
      link.download = "photo-" + photo.id + (png ? ".png" : ".jpg");
      link.href = URL.createObjectURL(blob);
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 30000);
    } catch {
      setError("Photo unavailable or unreadable. Refresh to check.");
    } finally {
      setBusy(false);
    }
  }

  if (!estimateId || !canAccessEstimates(role)) return null;
  return <Card>
    <h3>Private estimate photos</h3>
    <Btn sm onClick={() => setRefresh(v => v + 1)}>Refresh photos</Btn>
    {error ? <p role="alert">{error}</p> : !photos ? <p>Loading...</p> : !photos.length && <p>No saved photos.</p>}
    {photos?.map(photo => <p key={photo.id} style={{ overflowWrap: "anywhere" }}>
      {photo.filename} ({Math.ceil(photo.size_bytes / 1024)} KiB){" "}
      <Btn sm disabled={busy} onClick={() => download(photo)}>Download</Btn>
    </p>)}
  </Card>;
}
