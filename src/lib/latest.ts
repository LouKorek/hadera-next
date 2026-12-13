import { useCallback, useRef } from 'react'

/** Latest request wins: call it when a request starts; the returned check is true only while no newer request has started. */
export function useLatest() {
  const n = useRef(0)
  return useCallback(() => { const id = ++n.current; return () => id === n.current }, [])
}
