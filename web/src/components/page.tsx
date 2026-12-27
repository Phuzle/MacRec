// The parts every page is made of, after ferrybox's: a title, its actions,
// plain sections. No boxes around everything.

import * as React from "react"

import { cn } from "@/lib/utils"

// stacked: the title has the whole width and the actions go under it (a
// long, editable title).
export function PageHeader({
  title,
  badges,
  summary,
  actions,
  stacked,
}: {
  title: React.ReactNode
  badges?: React.ReactNode
  summary?: React.ReactNode
  actions?: React.ReactNode
  stacked?: boolean
}) {
  return (
    <header
      className={cn(
        "flex items-start gap-x-6 gap-y-3",
        stacked ? "flex-col" : "flex-wrap justify-between"
      )}
    >
      <div className={cn("min-w-0", stacked ? "w-full" : "flex-1 basis-64")}>
        <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
          <h1
            className={cn(
              "min-w-0 page-title break-words",
              stacked && "flex-1"
            )}
          >
            {title}
          </h1>
          {badges}
        </div>
        {summary && (
          <div className="mt-0.5 max-w-3xl text-muted-foreground">
            {summary}
          </div>
        )}
      </div>
      {actions && (
        <div className="flex flex-wrap items-center gap-2">{actions}</div>
      )}
    </header>
  )
}

// Section is a heading, a line about it, and its rows.
export function Section({
  title,
  description,
  actions,
  children,
  className,
}: {
  title: string
  description?: React.ReactNode
  actions?: React.ReactNode
  children: React.ReactNode
  className?: string
}) {
  return (
    <section
      className={cn("flex min-w-0 flex-col gap-2", className)}
      aria-label={title}
    >
      <div className="flex min-h-8 flex-wrap items-end justify-between gap-2">
        <div>
          <h2 className="section-title">{title}</h2>
          {description && (
            <p className="text-muted-foreground">{description}</p>
          )}
        </div>
        {actions && (
          <div className="flex flex-wrap items-center gap-2">{actions}</div>
        )}
      </div>
      <div className="flex flex-col divide-y border-y">{children}</div>
    </section>
  )
}

// Row is one setting: what it is on the left, its control on the right; on a
// phone, one under the other.
export function Row({
  label,
  description,
  htmlFor,
  children,
  disabled,
}: {
  label: React.ReactNode
  description?: React.ReactNode
  htmlFor?: string
  children?: React.ReactNode
  disabled?: boolean
}) {
  return (
    <div
      className={cn(
        "flex flex-col gap-2 py-3 sm:flex-row sm:items-center sm:justify-between sm:gap-6",
        disabled && "opacity-60"
      )}
    >
      <div className="min-w-0 flex-1">
        {htmlFor ? (
          <label htmlFor={htmlFor} className="font-medium">
            {label}
          </label>
        ) : (
          <div className="font-medium">{label}</div>
        )}
        {description && (
          <div className="text-muted-foreground">{description}</div>
        )}
      </div>
      {children && (
        <div className="flex shrink-0 flex-wrap items-center gap-2 sm:justify-end">
          {children}
        </div>
      )}
    </div>
  )
}

export function Facts({
  items,
}: {
  items: [label: string, value: React.ReactNode][]
}) {
  return (
    <dl className="flex flex-wrap gap-x-10 gap-y-4">
      {items.map(([label, value]) => (
        <div key={label} className="min-w-0">
          <dt className="text-muted-foreground">{label}</dt>
          <dd className="mt-0.5 min-w-0 tabular-nums">{value}</dd>
        </div>
      ))}
    </dl>
  )
}
