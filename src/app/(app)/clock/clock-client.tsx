"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { clockLookup, clockPunch } from "@/app/actions/attendance";
import { Button, Field, Notice, Spinner, inputCls } from "@/components/ui";
import { formatDuration, type MyAttendance } from "@/lib/attendance";
import { formatDate, formatTime } from "@/lib/time";

type Step = "login" | "ready" | "camera" | "done";

/** ลงเวลา: ใช้อีเมล+รหัสผ่านของตัวเอง (ไม่กระทบการล็อกอินของเครื่อง POS) → เลือกเข้า/ออก → ถ่ายรูป → บันทึก */
export function ClockClient() {
  const [step, setStep] = useState<Step>("login");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [kind, setKind] = useState<"in" | "out">("in");
  const [info, setInfo] = useState<MyAttendance | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [cameraError, setCameraError] = useState<string | null>(null);
  const [cameraReady, setCameraReady] = useState(false);
  const [cameraTry, setCameraTry] = useState(0);
  const [doneKind, setDoneKind] = useState<"in" | "out">("in");
  const videoRef = useRef<HTMLVideoElement>(null);
  const streamRef = useRef<MediaStream | null>(null);

  const stopCamera = useCallback(() => {
    streamRef.current?.getTracks().forEach((t) => t.stop());
    streamRef.current = null;
  }, []);
  useEffect(() => stopCamera, [stopCamera]);

  const reset = useCallback(() => {
    stopCamera();
    setStep("login"); setPassword(""); setEmail(""); setInfo(null); setError(null); setCameraError(null);
  }, [stopCamera]);

  // ลงเวลาสำเร็จแล้วล้างฟอร์มเอง (ไม่ทิ้งรหัสผ่านค้างหน้าจอ)
  useEffect(() => {
    if (step !== "done") return;
    const t = setTimeout(reset, 6000);
    return () => clearTimeout(t);
  }, [step, reset]);

  const login = async () => {
    setBusy(true); setError(null);
    try {
      const r = await clockLookup({ email, password });
      if (!r.ok) return setError(r.error);
      setInfo(r.data!);
      setKind(r.data!.status === "in" ? "out" : "in");
      setStep("ready");
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่"); } finally { setBusy(false); }
  };

  const openCamera = () => {
    setError(null); setCameraError(null); setCameraReady(false); setStep("camera"); setCameraTry((n) => n + 1);
  };

  // เปิดกล้องหลังจากหน้าจอ <video> แสดงแล้วเท่านั้น (ไม่งั้นไม่มีที่ให้ต่อภาพ) และบอกสาเหตุที่เปิดไม่ได้ให้ชัด
  useEffect(() => {
    if (step !== "camera") return;
    let alive = true;
    (async () => {
      if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) {
        return setCameraError("เบราว์เซอร์นี้เปิดกล้องไม่ได้ — ต้องเปิดผ่านลิงก์ https:// ของแอป (ไม่ใช่ลิงก์ในแอปอื่น เช่น LINE) แล้วลองใหม่");
      }
      try {
        let stream: MediaStream;
        try {
          stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: "user" }, audio: false });
        } catch (e) {
          if ((e as DOMException).name === "NotFoundError" || (e as DOMException).name === "OverconstrainedError") {
            stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });   // ไม่มีกล้องหน้า → กล้องไหนก็ได้
          } else throw e;
        }
        if (!alive) { stream.getTracks().forEach((t) => t.stop()); return; }
        streamRef.current = stream;
        const v = videoRef.current;
        if (v) { v.srcObject = stream; await v.play().catch(() => undefined); }
      } catch (e) {
        const name = (e as DOMException)?.name;
        setCameraError(
          name === "NotAllowedError" || name === "SecurityError"
            ? "ยังไม่ได้อนุญาตกล้อง — iPad: ตั้งค่า > Safari (หรือ Chrome) > กล้อง > อนุญาต แล้วโหลดหน้าใหม่"
            : name === "NotFoundError" ? "ไม่พบกล้องในเครื่องนี้"
            : name === "NotReadableError" ? "กล้องถูกใช้งานโดยแอปอื่นอยู่ — ปิดแอปนั้นแล้วลองใหม่"
            : `เปิดกล้องไม่ได้ (${name ?? "ไม่ทราบสาเหตุ"})`);
      }
    })();
    return () => { alive = false; stopCamera(); };
  }, [step, cameraTry, stopCamera]);

  const capture = async () => {
    const v = videoRef.current;
    if (!v || !v.videoWidth || !cameraReady || busy) return;
    const w = Math.min(480, v.videoWidth);
    const h = Math.round((v.videoHeight / v.videoWidth) * w);
    const canvas = document.createElement("canvas");
    canvas.width = w; canvas.height = h;
    canvas.getContext("2d")?.drawImage(v, 0, 0, w, h);
    const photo = canvas.toDataURL("image/jpeg", 0.7);
    setBusy(true); setError(null);
    try {
      const r = await clockPunch({ email, password, kind, photo });
      if (!r.ok) { setError(r.error); setStep("ready"); stopCamera(); return; }
      stopCamera();
      setInfo(r.data!); setDoneKind(kind); setPassword(""); setStep("done");
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่"); setStep("ready"); stopCamera(); } finally { setBusy(false); }
  };

  const today = info?.sessions.find((s) => new Date(s.in).toDateString() === new Date().toDateString());

  return (
    <div className="mx-auto max-w-lg space-y-4">
      {error && <Notice tone="error">{error}</Notice>}

      {step === "login" && (
        <form className="glass space-y-3 rounded-2xl p-4" onSubmit={(e) => { e.preventDefault(); void login(); }}>
          <Field label="อีเมล"><input className={inputCls} type="email" autoComplete="off" value={email} onChange={(e) => setEmail(e.target.value)} /></Field>
          <Field label="รหัสผ่าน"><input className={inputCls} type="password" autoComplete="off" value={password} onChange={(e) => setPassword(e.target.value)} /></Field>
          <Button variant="primary" size="lg" className="w-full" disabled={busy || !email.trim() || !password}>{busy ? <Spinner /> : "ถัดไป"}</Button>
          <p className="text-xs text-stone-500">รูปถ่ายใช้ตรวจเวลาทำงานเท่านั้น เก็บ 7 วันแล้วลบอัตโนมัติ</p>
        </form>
      )}

      {step === "ready" && info && (
        <div className="space-y-4">
          <div className="glass rounded-2xl p-4">
            <div className="text-lg font-semibold">{info.name}</div>
            <div className="text-sm text-stone-600">
              {info.status === "in" && info.since ? `เข้างานตั้งแต่ ${formatTime(info.since)}` : today ? `วันนี้เข้า ${formatTime(today.in)}${today.out ? ` ออก ${formatTime(today.out)}` : ""}` : "วันนี้ยังไม่ได้เข้างาน"}
            </div>
          </div>
          {info.can_clock ? (
            <>
              <div className="grid grid-cols-2 gap-2">
                {([["in", "เข้างาน"], ["out", "ออกงาน"]] as const).map(([k, label]) => (
                  <button key={k} type="button" disabled={(k === "in") === (info.status === "in")} onClick={() => setKind(k)}
                    className={`min-h-16 rounded-2xl border text-xl font-semibold disabled:opacity-40 ${kind === k ? "border-matcha-700 bg-matcha-700 text-white" : "border-stone-300 bg-white/80"}`}>{label}</button>
                ))}
              </div>
              <Button variant="primary" size="lg" className="w-full" onClick={openCamera}>ถ่ายรูปและบันทึก</Button>
            </>
          ) : <Notice tone="warn">บัญชีนี้ไม่ต้องลงเวลา</Notice>}
          <div className="glass rounded-2xl p-4">
            <div className="mb-2 flex items-baseline justify-between"><b>เดือนนี้</b><span className="tnum text-sm text-stone-600">รวม {formatDuration(info.total_seconds)}</span></div>
            {info.sessions.length === 0 ? <p className="text-sm text-stone-500">ยังไม่มีข้อมูล</p> : (
              <ul className="divide-y divide-stone-200/70 text-sm">
                {info.sessions.map((s) => (
                  <li key={s.in} className="flex justify-between py-1.5">
                    <span>{formatDate(new Date(s.in).toLocaleDateString("sv-SE", { timeZone: "Asia/Bangkok" }))}</span>
                    <span className="tnum">{formatTime(s.in)} – {s.out ? formatTime(s.out) : "กำลังทำงาน"}{s.seconds !== null && ` · ${formatDuration(s.seconds)}`}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <Button className="w-full" onClick={reset}>ยกเลิก</Button>
        </div>
      )}

      {step === "camera" && (
        <div className="glass space-y-3 rounded-2xl p-4">
          {cameraError ? <Notice tone="error">{cameraError}</Notice> : (
            <video ref={videoRef} playsInline muted autoPlay onLoadedMetadata={() => setCameraReady(true)} className="aspect-[4/3] w-full -scale-x-100 rounded-xl bg-stone-900 object-cover" />
          )}
          <div className="flex gap-2">
            <Button className="flex-1" disabled={busy} onClick={() => { stopCamera(); setStep("ready"); }}>กลับ</Button>
            {cameraError
              ? <Button variant="primary" className="flex-[2]" onClick={openCamera}>ลองเปิดกล้องอีกครั้ง</Button>
              : <Button variant="primary" size="lg" className="flex-[2]" disabled={busy || !cameraReady} onClick={capture}>{busy ? <Spinner /> : `ถ่ายและบันทึก${kind === "in" ? "เข้างาน" : "ออกงาน"}`}</Button>}
          </div>
        </div>
      )}

      {step === "done" && info && (
        <div className="glass space-y-2 rounded-2xl p-6 text-center">
          <div className="text-4xl">✅</div>
          <div className="text-lg font-semibold">{doneKind === "in" ? "บันทึกเข้างานแล้ว" : "บันทึกออกงานแล้ว"}</div>
          <div className="text-stone-600">{info.name} · {formatTime(new Date().toISOString())}</div>
          <Button className="mt-2 w-full" onClick={reset}>เสร็จสิ้น</Button>
        </div>
      )}
    </div>
  );
}
