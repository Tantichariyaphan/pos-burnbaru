import type { Metadata } from "next";
import { LiffApp } from "./liff-app";

export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "BURN BARU CLUB", robots: { index: false, follow: false } };

export default function LiffPage() {
  const custom = (process.env.LINE_ADD_FRIEND_URL ?? "").trim();
  const oa = (process.env.LINE_OA_BASIC_ID ?? "").trim();
  const addFriendUrl = /^https:\/\/lin\.ee\/[A-Za-z0-9_-]+$/.test(custom) ? custom
    : /^@?[A-Za-z0-9._-]{2,40}$/.test(oa) ? `https://line.me/R/ti/p/${oa.startsWith("@") ? "%40" + oa.slice(1) : oa}`
    : "https://lin.ee/RSGXjhL";
  return <LiffApp liffId={process.env.NEXT_PUBLIC_LIFF_ID ?? ""} addFriendUrl={addFriendUrl} />;
}
