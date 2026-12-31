import { StrictMode } from "react"
import { createRoot } from "react-dom/client"
import { MotionConfig } from "motion/react"

import "./index.css"
import { App } from "./App.tsx"
import { ThemeProvider } from "@/components/theme-provider.tsx"
import { TooltipProvider } from "@/components/ui/tooltip"
import { LiveProvider } from "@/lib/use-live"

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <ThemeProvider storageKey="macrec-theme">
      {/* With reduced motion, motion keeps fades and drops movement. */}
      <MotionConfig reducedMotion="user">
        <TooltipProvider>
          <LiveProvider>
            <App />
          </LiveProvider>
        </TooltipProvider>
      </MotionConfig>
    </ThemeProvider>
  </StrictMode>
)
