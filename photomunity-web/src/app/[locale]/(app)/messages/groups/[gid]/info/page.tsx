"use client";

import { useQuery } from "@tanstack/react-query";
import { useParams } from "next/navigation";
import { GroupInfo, GroupMissing } from "@/components/groups";
import { ApiError, api } from "@/lib/api";
import { useMe } from "@/lib/hooks";
import type { Group } from "@/lib/types";

export default function GroupInfoPage() {
  const { gid } = useParams<{ gid: string }>();
  const { data: me } = useMe();
  const q = useQuery({ queryKey: ["group", gid], queryFn: () => api<Group>(`groups/${gid}`), retry: (n, e) => !(e instanceof ApiError && e.status === 404) && n < 2 });
  if (q.error) return <GroupMissing error={q.error} />;
  if (!q.data || !me) return <div className="h-full" aria-busy />;
  return <GroupInfo key={gid} group={q.data} meId={me.id} />;
}
