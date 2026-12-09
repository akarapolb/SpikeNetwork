#ifndef SPIKE_ENGINE_H
#define SPIKE_ENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SpikeEngine SpikeEngine;

/// Open an engine whose state lives in `data_dir`. Returns NULL on error.
SpikeEngine *spike_open(const char *data_dir);

/// Run one JSON command. Blocking: call off the main actor.
/// Always returns a NUL-terminated UTF-8 JSON string (`{"ok":...}` or `{"err":"..."}`).
/// Caller must free the returned string with `spike_free_string`.
char *spike_call(SpikeEngine *engine, const char *command, const char *args_json);

/// Free a string returned by `spike_call`.
void spike_free_string(char *s);

/// Close an engine returned by `spike_open`.
void spike_close(SpikeEngine *engine);

#ifdef __cplusplus
}
#endif

#endif /* SPIKE_ENGINE_H */
