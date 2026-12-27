import {
  CameraIcon,
  CircleCheckIcon,
  CircleDashedIcon,
  CircleXIcon,
  MicIcon,
  MonitorIcon,
} from "lucide-react"

import { Button } from "@/components/ui/button"
import { api, type Permission, type PermissionKind } from "@/lib/api"
import { run } from "@/lib/actions"
import { cn } from "@/lib/utils"

export const permissionText: Record<
  PermissionKind,
  {
    title: string
    why: string
    icon: React.ComponentType<{ className?: string }>
  }
> = {
  screen: {
    title: "Screen Recording",
    why: "To record the screen and the sound your Mac plays.",
    icon: MonitorIcon,
  },
  microphone: {
    title: "Microphone",
    why: "To record your voice.",
    icon: MicIcon,
  },
  camera: {
    title: "Camera",
    why: "Only for the camera bubble. You can skip it.",
    icon: CameraIcon,
  },
}

const stateText: Record<Permission, string> = {
  granted: "Allowed",
  denied: "Not allowed",
  unknown: "Not asked yet",
}

// askPermission asks macOS (or opens System Settings when macOS won't ask again).
export function askPermission(kind: PermissionKind) {
  return run(() => api.requestPermission(kind), {
    success: (v) =>
      v.openedSystemSettings
        ? {
            title: "Opened System Settings",
            description:
              kind === "screen"
                ? "Turn on MacRec under Privacy & Security › Screen & System Audio Recording, then reopen MacRec. If it's already on, remove MacRec with −, add it again with +, and reopen MacRec."
                : `Turn on MacRec under Privacy & Security › ${permissionText[kind].title}.`,
          }
        : null,
    error: `Could not ask for ${permissionText[kind].title}`,
  })
}

// PermissionState is the light and its word.
export function PermissionState({ value }: { value: Permission | undefined }) {
  const v = value ?? "unknown"
  const Icon =
    v === "granted"
      ? CircleCheckIcon
      : v === "denied"
        ? CircleXIcon
        : CircleDashedIcon
  return (
    <span
      className={cn(
        "inline-flex items-center gap-1.5",
        v === "granted"
          ? "text-ok-text"
          : v === "denied"
            ? "text-bad-text"
            : "text-muted-foreground"
      )}
    >
      <Icon className="size-4" aria-hidden />
      {stateText[v]}
    </span>
  )
}

export function FixButton({
  kind,
  value,
  size = "sm",
}: {
  kind: PermissionKind
  value: Permission | undefined
  size?: "sm" | "default"
}) {
  if (value === "granted") return null
  return (
    <Button
      size={size}
      variant={value === "denied" ? "outline" : "default"}
      onClick={() => askPermission(kind)}
    >
      {value === "denied" ? "Fix in System Settings" : "Allow"}
    </Button>
  )
}
