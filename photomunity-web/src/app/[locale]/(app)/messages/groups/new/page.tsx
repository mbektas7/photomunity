"use client";

import { NewGroup } from "@/components/groups";
import { useMe } from "@/lib/hooks";

export default function NewGroupPage() {
  const { data: me } = useMe();
  if (!me) return <div className="h-full" aria-busy />;
  return <NewGroup meId={me.id} />;
}
