# Computer-use regression workflow

1. Record the exact build, provider, starting surface, expected user-visible effect, and protected inputs. Keep private fixtures and traces out of Git.
2. Reduce each failure to one interaction on disposable data. Compare a normal and interrupted run with the same reference behavior. Check saved traces before new capture. Label observations and hypotheses separately.
3. Trace window identity, focused element ancestry, modal state, dispatched input, resulting focus and independent readback. Bound each diagnostic request to eight seconds and collect a stack or last event on timeout. Count timeouts and retries. Never blindly replay an uncertain write.
4. Fix shared capabilities. Keep app names, benchmark answers, completion rules and recovery strategy out of execution code. An authorized agent gets fresh state or an explicit interruption instead of a hidden approval wait. Preserve permission scope, secure fields and user cancellation.
5. Check the affected primitive across applications and changed focus. Use focused tests before rebuilding. Verify effects independently of dispatch receipts, including original bytes, exact output and duplicate count.
6. Rerun failed workflows, then the complete suite on one pinned binary. Record cold starts, interventions, per-call and wall times, outcomes and all retries. A missing readback or an invalid harness run is not a pass. Never splice results across builds.
