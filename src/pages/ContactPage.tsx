import { useRef, useState, type FormEvent } from "react";
import type { PublicPageProps } from "../appTypes";
import { contactError, submitContact, type ContactDetails } from "../features/intake/contact";
import { B, INP } from "../theme";

export default function ContactPage({ setPage }: PublicPageProps) {
  const [sent, setSent] = useState(false);
  const [details, setDetails] = useState<ContactDetails>({ name: "", phone: "", message: "" });
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const busy = useRef(false);
  const attempt = useRef<{ id: string; body: string } | null>(null);
  const label = { display: "block", fontSize: ".8rem", fontWeight: 700, color: B.dark, marginBottom: 4 };

  async function send(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy.current) return;
    const problem = contactError(details);
    setError(problem);
    if (problem) return;
    busy.current = true;
    setPending(true);
    try {
      const body = JSON.stringify(details);
      if (attempt.current?.body !== body) attempt.current = { id: crypto.randomUUID(), body };
      await submitContact(attempt.current.id, details);
      setSent(true);
    } catch {
      setError("We couldn't confirm your message. Retry with the same details or call (404) 861-4594.");
    } finally {
      busy.current = false;
      setPending(false);
    }
  }

  return (
    <div style={{ background: B.sand, minHeight: "100vh" }}>
      <div style={{ background: B.dark, padding: "48px 16px 40px", textAlign: "center" }}>
        <h1 style={{ fontSize: "2rem", fontWeight: 700, color: B.white, marginBottom: 8 }}>Contact Us</h1>
        <p style={{ color: "rgba(255,255,255,.6)", fontSize: ".9rem" }}>Reach out with questions or to discuss your project.</p>
      </div>
      <div style={{ maxWidth: 700, margin: "0 auto", padding: "40px 16px 60px" }}>
        <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(200px,1fr))", gap: 14, marginBottom: 24 }}>
          {[{ icon: "ti-phone", l: "Phone", v: "(404) 861-4594", href: "tel:4048614594" }, { icon: "ti-map-pin", l: "Location", v: "Thomaston, GA 30286" }, { icon: "ti-clock", l: "Hours", v: "Mon-Sat 7am-6pm" }].map(({ icon, l, v, href }) => (
            <div key={l} style={{ background: B.white, borderRadius: 8, padding: "18px 16px", border: `1px solid ${B.border}`, textAlign: "center" }}>
              <i className={`ti ${icon}`} style={{ fontSize: 24, color: B.bronze, marginBottom: 8, display: "block" }} aria-hidden="true" />
              <div style={{ fontSize: ".72rem", color: B.gray, marginBottom: 3, textTransform: "uppercase", letterSpacing: .5 }}>{l}</div>
              {href ? <a href={href} style={{ fontWeight: 700, color: B.dark, fontSize: ".88rem", textDecoration: "none" }}>{v}</a> : <div style={{ fontWeight: 700, color: B.dark, fontSize: ".88rem" }}>{v}</div>}
            </div>
          ))}
        </div>
        <div style={{ background: B.white, borderRadius: 10, padding: "28px 24px", border: `1px solid ${B.border}` }}>
          {sent ? <div style={{ textAlign: "center", padding: "20px 0" }}>
            <i className="ti ti-circle-check" style={{ fontSize: 40, color: "#1E8449", marginBottom: 12, display: "block" }} aria-hidden="true" />
            <h3 role="status" style={{ fontWeight: 700, color: B.dark, marginBottom: 6 }}>Message received!</h3>
            <p style={{ color: B.gray, fontSize: ".85rem" }}>Your message is saved for our team to review. For a faster response, <a href="tel:4048614594" style={{ color: B.bronze }}>give us a call</a>.</p>
          </div> : <form onSubmit={send} aria-busy={pending} noValidate>
            <h2 style={{ color: B.dark, fontSize: "1.1rem", marginBottom: 16 }}>Send a Message</h2>
            <fieldset disabled={pending} style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }}>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(180px,1fr))", gap: 12, marginBottom: 12 }}>
                <label style={label}>Name
                  <input style={INP} required autoComplete="name" maxLength={100} value={details.name}
                    onChange={e => setDetails({ ...details, name: e.target.value })} />
                </label>
                <label style={label}>Phone
                  <input style={INP} required type="tel" autoComplete="tel" maxLength={30} value={details.phone}
                    onChange={e => setDetails({ ...details, phone: e.target.value })} />
                </label>
              </div>
              <label style={label}>Message
                <textarea style={{ ...INP, resize: "vertical", minHeight: 100 }} required maxLength={2000}
                  value={details.message} onChange={e => setDetails({ ...details, message: e.target.value })} />
              </label>
              <p style={{ color: B.gray, fontSize: ".8rem" }}>All fields required. Message length 5 to 2,000 characters.</p>
              {error && <p role="alert" style={{ color: "#922B21" }}>{error}</p>}
              <div style={{ display: "flex", flexWrap: "wrap", gap: 10, marginTop: 12 }}>
                <button className="oak-button oak-button--primary" type="submit"
                  style={{ flex: 1, padding: 12, background: B.green, color: B.white, border: 0, borderRadius: 6 }}>
                  {pending ? "Sending..." : "Send Message"}
                </button>
                <button className="oak-button oak-button--outlineDark" type="button"
                  style={{ padding: 12, color: B.dark }} onClick={() => setPage("estimate")}>Get Estimate</button>
              </div>
            </fieldset>
          </form>}
        </div>
      </div>
    </div>
  );
}
