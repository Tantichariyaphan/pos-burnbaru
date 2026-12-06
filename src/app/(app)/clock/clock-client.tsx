"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { clockLookup, clockPunch } from "@/app/actions/attendance";
import { Button, Field, Notice, Spinner, inputCls } from "@/components/ui";
import { formatDuration, type MyAttendance } from "@/lib/attendance";
import { formatDate, formatTime } from "@/lib/time";

type Cam = "starting" | "live" | "failed";
const PHOTO_W = 480;

function frameToJpeg(src: CanvasImageSource, sw: number, sh: number): string | null {
  if (!sw || !sh) return null;
  const w = Math.min(PHOTO_W, sw);
  const canvas = document.createElement("canvas");
  canvas.width = w; canvas.height = Math.round((sh / sw) * w);
  canvas.getContext("2d")?.drawImage(src, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL("image/jpeg", 0.7);
}

async function fileToJpeg(file: File): Promise<string | null> {
  const url = URL.createObjectURL(file);
  try {
    const img = new Image();
    img.src = url;
    await img.decode();
    return frameToJpeg(img, img.naturalWidth, img.naturalHeight);
  } catch { return null; } finally { URL.revokeObjectURL(url); }
}

/**
 * ลงเวลาหน้าเดียว: กรอกอีเมล/รหัสผ่านของตัวเอง → กด "เข้างาน" หรือ "ออกงาน" → ถ่ายรูปอัตโนมัติจากกล้องที่เปิดอยู่ → บันทึก
 * กล้องในเบราว์เซอร์เปิดไม่ได้ → ใช้กล้องของเครื่อง (ปุ่มถ่ายรูป) แทนได้
 */
export function ClockClient() {
  const emailRef = useRef<HTMLInputElement>(null);
  const passRef = useRef<HTMLInputElement>(null);
  const videoRef = useRef<HTMLVideoElement>(null);
  const streamRef = useRef<MediaStream | null>(null);
  const [cam, setCam] = useState<Cam>("starting");
  const [camMsg, setCamMsg] = useState<string | null>(null);
  const [camTry, setCamTry] = useState(0);
  const [shot, setShot] = useState<string | null>(null);       // รูปจากกล้องเครื่อง (ทางสำรอง)
  const [busy, setBusy] = useState<"in" | "out" | "view" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [done, setDone] = useState<{ kind: "in" | "out"; info: MyAttendance; at: string } | null>(null);
  const [view, setView] = useState<MyAttendance | null>(null);

  const stopCamera = useCallback(() => {
    streamRef.current?.getTracks().forEach((t) => t.stop());
    streamRef.current = null;
  }, []);

  useEffect(() => {
    let alive = true;
    setCam("starting"); setCamMsg(null);
    (async () => {
      if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) {
        setCam("failed"); setCamMsg("เบราว์เซอร์นี้เปิดกล้องตรง ๆ ไม่ได้ — กดปุ่ม “ถ่ายรูปด้วยกล้องเครื่อง” แทน");
        return;
      }
      try {
        let stream: MediaStream;
        try {
          stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: "user" }, audio: false });
        } catch (e) {
          const n = (e as DOMException).name;
          if (n === "NotFoundError" || n === "OverconstrainedError") stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
          else throw e;
        }
        if (!alive) { stream.getTracks().forEach((t) => t.stop()); return; }
        streamRef.current = stream;
        const v = videoRef.current;
        if (v) { v.srcObject = stream; await v.play().catch(() => undefined); }
        setCam("live");
      } catch (e) {
        if (!alive) return;
        const n = (e as DOMException)?.name;
        setCam("failed");
        setCamMsg(n === "NotAllowedError" || n === "SecurityError" ? "ยังไม่ได้อนุญาตกล้อง — ตั้งค่า > Safari > กล้อง > อนุญาต แล้วกด “เปิดกล้องอีกครั้ง” (หรือใช้ปุ่มถ่ายรูปด้วยกล้องเครื่อง)"
          : n === "NotFoundError" ? "ไม่พบกล้องในเครื่องนี้ — ใช้ปุ่มถ่ายรูปด้วยกล้องเครื่อง"
          : n === "NotReadableError" ? "กล้องถูกใช้โดยแอปอื่นอยู่ — ปิดแอปนั้นแล้วกด “เปิดกล้องอีกครั้ง”"
          : `เปิดกล้องไม่ได้ (${n ?? "ไม่ทราบสาเหตุ"}) — ใช้ปุ่มถ่ายรูปด้วยกล้องเครื่อง`);
      }
    })();
    return () => { alive = false; stopCamera(); };
  }, [camTry, stopCamera]);

  const clearForm = useCallback(() => {
    if (emailRef.current) emailRef.current.value = "";
    if (passRef.current) passRef.current.value = "";
    setShot(null); setError(null); setView(null);
  }, []);

  // สำเร็จแล้วล้างรหัสผ่านทันที และล้างหน้าจอเองหลังจากนั้นสักพัก
  useEffect(() => {
    if (!done) return;
    const t = setTimeout(() => { setDone(null); clearForm(); }, 10_000);
    return () => clearTimeout(t);
  }, [done, clearForm]);

  const creds = () => {
    const email = emailRef.current?.value.trim() ?? "";
    const password = passRef.current?.value ?? "";
    if (!email || !password) { setError("กรอกอีเมลและรหัสผ่านก่อน"); return null; }
    return { email, password };
  };

  const takePhoto = (): string | null => {
    if (shot) return shot;
    const v = videoRef.current;
    if (cam === "live" && v && v.videoWidth) return frameToJpeg(v, v.videoWidth, v.videoHeight);
    return null;
  };

  const punch = async (kind: "in" | "out") => {
    if (busy) return;
    setError(null);
    const c = creds();
    if (!c) return;
    const photo = takePhoto();
    if (!photo) { setError(cam === "live" ? "กล้องยังไม่พร้อม รอสักครู่แล้วกดอีกครั้ง" : "ยังไม่มีรูป — กด “ถ่ายรูปด้วยกล้องเครื่อง” ก่อน"); return; }
    setBusy(kind);
    try {
      const r = await clockPunch({ ...c, kind, photo });
      if (!r.ok) return setError(r.error);
      if (passRef.current) passRef.current.value = "";
      setDone({ kind, info: r.data!, at: new Date().toISOString() });
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณากดอีกครั้ง"); } finally { setBusy(null); }
  };

  const lookup = async () => {
    if (busy) return;
    setError(null);
    const c = creds();
    if (!c) return;
    setBusy("view");
    try {
      const r = await clockLookup(c);
      if (!r.ok) return setError(r.error);
      setView(r.data!);
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณากดอีกครั้ง"); } finally { setBusy(null); }
  };

  const onFile = async (f: File | undefined) => {
    if (!f) return;
    const j = await fileToJpeg(f);
    if (!j) return setError("อ่านรูปไม่ได้ ลองถ่ายใหม่");
    setError(null); setShot(j);
  };

  const sessionsOf = (i: MyAttendance) => (
    <div className="glass rounded-2xl p-4">
      <div className="mb-2 flex items-baseline justify-between"><b>เดือนนี้</b><span className="tnum text-sm text-stone-600">รวม {formatDuration(i.total_seconds)}</span></div>
      {i.sessions.length === 0 ? <p className="text-sm text-stone-500">ยังไม่มีข้อมูล</p> : (
        <ul className="divide-y divide-stone-200/70 text-sm">
          {i.sessions.map((s) => (
            <li key={s.in} className="flex justify-between py-1.5">
              <span>{formatDate(new Date(s.in).toLocaleDateString("sv-SE", { timeZone: "Asia/Bangkok" }))}</span>
              <span className="tnum">{formatTime(s.in)} – {s.out ? formatTime(s.out) : "กำลังทำงาน"}{s.seconds !== null && ` · ${formatDuration(s.seconds)}`}</span>
            </li>
          ))}
        </ul>
      )}
    </div>
  );

  if (done) {
    return (
      <div className="mx-auto max-w-lg space-y-4">
        <div className="glass space-y-2 rounded-2xl p-6 text-center">
          <div className="text-4xl">✅</div>
          <div className="text-lg font-semibold">{done.kind === "in" ? "บันทึกเข้างานแล้ว" : "บันทึกออกงานแล้ว"}</div>
          <div className="text-stone-600">{done.info.name} · {formatTime(done.at)}</div>
          <Button className="mt-2 w-full" onClick={() => { setDone(null); clearForm(); }}>เสร็จสิ้น</Button>
        </div>
        {sessionsOf(done.info)}
      </div>
    );
  }

  return (
    <div className="mx-auto max-w-lg space-y-4">
      {error && <Notice tone="error">{error}</Notice>}
      <div className="glass space-y-3 rounded-2xl p-4">
        <div className="relative aspect-[4/3] w-full overflow-hidden rounded-xl bg-stone-900">
          {/* วิดีโออยู่ใน DOM และแสดงตลอด (iOS ไม่เล่นวิดีโอที่ซ่อนอยู่) ส่วนอื่นวางทับด้านบน */}
          <video ref={videoRef} playsInline muted autoPlay className="absolute inset-0 h-full w-full -scale-x-100 object-cover" />
          {cam === "starting" && !shot && <div className="absolute inset-0 flex items-center justify-center bg-stone-100 text-stone-500"><Spinner /></div>}
          {cam === "failed" && !shot && <div className="absolute inset-0 flex items-center justify-center bg-stone-100 p-4 text-center text-sm text-stone-600">{camMsg}</div>}
          {/* eslint-disable-next-line @next/next/no-img-element */}
          {shot && <img src={shot} alt="รูปที่ถ่าย" className="absolute inset-0 h-full w-full -scale-x-100 object-cover" />}
        </div>
        <div className="flex flex-wrap gap-2">
          <label className="inline-flex min-h-11 flex-1 cursor-pointer items-center justify-center rounded-xl border border-stone-300 bg-white/80 px-4 text-sm font-medium active:bg-stone-100">
            {shot ? "ถ่ายรูปใหม่" : "ถ่ายรูปด้วยกล้องเครื่อง"}
            <input type="file" accept="image/*" capture="user" className="sr-only" onChange={(e) => { void onFile(e.target.files?.[0]); e.target.value = ""; }} />
          </label>
          {shot && <Button className="flex-1" onClick={() => setShot(null)}>ใช้กล้องสด</Button>}
          {cam === "failed" && !shot && <Button className="flex-1" onClick={() => setCamTry((n) => n + 1)}>เปิดกล้องอีกครั้ง</Button>}
        </div>
      </div>

      <div className="glass space-y-3 rounded-2xl p-4">
        <Field label="อีเมล"><input ref={emailRef} className={inputCls} type="email" name="clock-email" autoComplete="off" autoCapitalize="none" /></Field>
        <Field label="รหัสผ่าน"><input ref={passRef} className={inputCls} type="password" name="clock-password" autoComplete="off" /></Field>
        <div className="grid grid-cols-2 gap-2">
          <Button variant="primary" size="lg" disabled={!!busy} onClick={() => void punch("in")}>{busy === "in" ? <Spinner /> : "เข้างาน"}</Button>
          <Button variant="primary" size="lg" disabled={!!busy} onClick={() => void punch("out")}>{busy === "out" ? <Spinner /> : "ออกงาน"}</Button>
        </div>
        <Button className="w-full" disabled={!!busy} onClick={() => void lookup()}>{busy === "view" ? <Spinner /> : "ดูเวลาทำงานของฉัน"}</Button>
        <p className="text-xs text-stone-500">รูปถ่ายใช้ตรวจเวลาทำงานเท่านั้น เก็บ 7 วันแล้วลบอัตโนมัติ</p>
      </div>

      {view && (
        <>
          <div className="glass rounded-2xl p-4">
            <div className="text-lg font-semibold">{view.name}</div>
            <div className="text-sm text-stone-600">{view.status === "in" && view.since ? `เข้างานตั้งแต่ ${formatTime(view.since)}` : "ยังไม่ได้เข้างาน"}</div>
          </div>
          {sessionsOf(view)}
        </>
      )}
    </div>
  );
}
