import { cn } from "@/lib/utils"

// BrandMark is MacRec's icon: a record button on ferrybox's dark tile. The
// colours are the brand's own, the same in light and dark mode.
export function BrandMark({
  className,
  ...props
}: React.ComponentProps<"svg">) {
  return (
    <svg
      viewBox="0 0 64 64"
      aria-hidden="true"
      className={cn("size-8 shrink-0", className)}
      {...props}
    >
      <rect width="64" height="64" rx="14" fill="#18181b" />
      <circle
        cx="32"
        cy="32"
        r="17"
        fill="none"
        stroke="#fafafa"
        strokeWidth="4"
      />
      <circle cx="32" cy="32" r="9" fill="#e5484d" />
    </svg>
  )
}
