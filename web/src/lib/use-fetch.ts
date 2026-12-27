import * as React from "react"

import { errorText } from "@/lib/actions"

// useFetch loads something once (and again on reload or when deps change).
export function useFetch<T>(
  load: () => Promise<T>,
  deps: React.DependencyList = []
) {
  const [data, setData] = React.useState<T>()
  const [error, setError] = React.useState<string>()
  const [n, setN] = React.useState(0)
  const fn = React.useRef(load)
  React.useLayoutEffect(() => {
    fn.current = load
  })
  React.useEffect(() => {
    let live = true
    fn.current().then(
      (v) => {
        if (!live) return
        setData(v)
        setError(undefined)
      },
      (e) => live && setError(errorText(e).title)
    )
    return () => {
      live = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [n, ...deps])
  const reload = React.useCallback(() => setN((x) => x + 1), [])
  return { data, error, reload }
}
