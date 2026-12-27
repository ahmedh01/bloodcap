// C ABI between the Blood app and Apple's media frameworks.
// Text goes in as UTF-8 (pointer, length). Text comes out into a caller buffer; the return is the byte count.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Permissions and devices
uint32_t bs_perm(uint32_t kind);          // 0 screen, 1 mic, 2 camera, 3 pressed keys -> 0 unknown, 1 granted, 2 denied
void     bs_perm_request(uint32_t kind);  // 4 opens the settings for 3, which macOS asks about only once
size_t   bs_sources(uint8_t *out, size_t cap); // JSON {displays, windows, cameras}; "" while still loading
void     bs_sources_refresh(void);

// Microphones
size_t   bs_mics(uint8_t *out, size_t cap); // JSON {standard, all: [{id, name}]}; standard is the id macOS would use
void     bs_mic_watch(const uint8_t *id, size_t n); // listen to this one for its level; an empty id stops
double   bs_mic_level(void); // the loudest sound since the last call, 0 to 1, from the watch or the recording

// Recorder
int32_t  bs_rec_start(const uint8_t *json, size_t n);
void     bs_rec_warm(const uint8_t *camera, size_t n); // turn the camera on ahead of bs_rec_start
void     bs_rec_cool(void);  // turn it off again if the recording never starts
void     bs_rec_pause(void);
void     bs_rec_resume(void);
void     bs_rec_stop(void);
// For a recording started with `led`: glides the drawn mouse to a spot, 0 to 1 from the picture's top left,
// and clicks there. Returns the seconds that takes, -1 when there is no such recording, -2 while it is paused
double   bs_rec_mouse(double x, double y, uint32_t click);
size_t   bs_rec_status(uint8_t *out, size_t cap); // JSON {state, seconds, error, mic, heard, quiet, ...}

// The microphone's loudest sound, 0 to 1, in each 0.05 s before recorded second `end`, oldest first
size_t   bs_rec_loudness(double end, float *out, size_t cap);

// "Redo that": what the last few minutes sounded and looked like, in recorded seconds
uint32_t bs_replay_play(double from, double to, uint32_t hush); // 0 when there is nothing to hear; hush plays it silently
uint32_t bs_replay_tape(double seconds, uint32_t hush); // a tape winding back; 0 when the user turned interface sounds off
void     bs_replay_stop(void); // both
uint32_t bs_replay_playing(void);
uint64_t bs_replay_picture(double t, double slide); // CVPixelBufferRef, valid until the next call; 0 when there is none
uint32_t bs_less_motion(void); // the user asked macOS for less movement
double   bs_beside_x(double w, double h); // where a window next to the recording panel goes
double   bs_beside_y(double w, double h);
double   bs_beside_low(double w, double h); // the same, level with the panel's bottom

// Media
size_t   bs_changes(const uint8_t *path, size_t n, double *out, size_t cap); // the seconds at which the picture changed; returns how many
size_t   bs_probe(const uint8_t *path, size_t n, uint8_t *out, size_t cap);

// Preview player
int32_t  bs_preview_load(const uint8_t *json, size_t n, const float *frames, size_t count, uint32_t max_side);
void     bs_preview_play(void);
void     bs_preview_pause(void);
void     bs_preview_seek(double t);
double   bs_preview_time(void);
uint32_t bs_preview_playing(void);
uint64_t bs_preview_frame(void); // CVPixelBufferRef when a new frame is ready, else 0

// Recording a voice over the preview
int32_t  bs_voice_open(const uint8_t *path, size_t n, const uint8_t *mic, size_t mic_n, uint32_t fake); // wakes the microphone and mutes the preview; -1 without one. fake beeps instead, for tests
void     bs_voice_go(void);   // starts keeping it; call as the preview starts to play
size_t   bs_voice_stop(uint8_t *out, size_t cap); // JSON {seconds, at}: how long the file is, and the preview's second it starts at. 0 when there is nothing
void     bs_voice_drop(void); // stops without keeping it
double   bs_sound_seconds(const uint8_t *path, size_t n); // 0 when it is not a sound file

// Render to files
// Queue one movie (first = 1 empties the queue), then start them all. -3 while some are running.
int32_t  bs_export_add(const uint8_t *json, size_t n, const float *frames, size_t count, const uint8_t *out, size_t out_n, uint32_t first);
int32_t  bs_export_go(void);
size_t   bs_export_done(void); // how many are finished
double   bs_export_progress(void); // 0..1 running, 2 done, -1 failed, -2 idle
size_t   bs_export_error(uint8_t *out, size_t cap);
void     bs_export_cancel(void);
int32_t  bs_still(const uint8_t *json, size_t n, const float *frames, size_t count, double t, uint32_t max_side, const uint8_t *out, size_t out_n);

// On-device speech to text
int32_t  bs_transcribe_start(const uint8_t *path, size_t n);
size_t   bs_transcribe_sound(size_t from, float *out, size_t cap); // the voice at 8 kHz; 0 at the end, which also lets go of it
size_t   bs_transcribe_poll(uint8_t *out, size_t cap); // "" while running, else JSON {words} or {error}

// Desktop helpers
size_t   bs_pick_video(uint8_t *out, size_t cap);
void     bs_reveal(const uint8_t *paths, size_t n); // selects them in Finder, one path a line
int32_t  bs_trash(const uint8_t *path, size_t n); // 0 when it is in the Trash. Tests set BLOODCAP_TRASH to use a folder instead
uint64_t bs_folder_bytes(const uint8_t *path, size_t n);

// Writes BGRA pixels as a PNG, for checking the window without a screen
int32_t  bs_png(const uint8_t *px, size_t n, uint32_t w, uint32_t h, const uint8_t *out, size_t out_n);
double   bs_panel_x(double w, double h); // where the recording panel opens, in screen points
double   bs_panel_y(double w, double h);
void     bs_panel_grab(void);            // the mouse went down on the panel
uint32_t bs_panel_drag(void);            // follow the mouse; 0 once it is released
// Control-Option-Command P, S and R, in any app, only while recording
uint32_t bs_keys_on(void);   // 1 when all are ours
void     bs_keys_off(void);
uint32_t bs_keys_next(void); // the oldest press not yet handed over: 1 pause or resume, 2 stop, 3 redo that, 0 none
// Choosing part of a display by dragging. Points from the display's top left; a zero width means none
void     bs_area_open(uint32_t display, double x, double y, double w, double h); // starts from this area if it fits
size_t   bs_area_poll(uint8_t *out, size_t cap); // "" while choosing, else JSON {display, x, y, w, h}; w is 0 if cancelled
void     bs_area_outline(uint32_t display, double x, double y, double w, double h); // a zero width takes it away
// The icon in the menu bar
void     bs_menu_open(void);
void     bs_menu_set(const uint8_t *json, size_t n); // JSON {icon, busy, items: [{id, title, on, sub}]}
uint32_t bs_menu_next(void);   // the oldest choice not yet handed over, 0 none. Cmd-Q and Dock clicks come here too
uint32_t bs_screen_here(void); // the display the pointer is on
void     bs_front(void);       // brings the open window to the front
void     bs_pump(double seconds); // serves the main run loop when no window does

// Moving on to a newly installed version
uint32_t bs_newer(void); // 1 when another version was installed since this one started
uint32_t bs_input_waits(uint32_t ms); // 1 as soon as stdin has something to read or is closed, 0 after ms without
void     bs_become(void); // the agent's helper turns into the new version, with the same stdin and stdout. Returns only if it fails
int32_t  bs_reopen(uint32_t front); // opens the app again as soon as this one has quit; 0 when that is arranged
double   bs_untouched(void); // seconds since the user last used the mouse or keyboard in this app
size_t   bs_window_place(uint8_t *out, size_t cap); // JSON {x, y, w, h, front} of the main window; no width without one
void     bs_window_put(double x, double y, double w, double h);
uint32_t bs_update_can(void); // 0 when this app can update itself, 1 when nobody signed it, 2 when it is in a place it cannot write to
void     bs_update_start(const uint8_t *feed, size_t n); // looks for a newer version and downloads it. feed is what GitHub says about the latest release
size_t   bs_update_state(uint8_t *out, size_t cap); // JSON {state, version, error}; state is empty, checking, none, downloading, ready or failed
int32_t  bs_update_put(void); // when ready: puts it where this one is; bs_newer then says so
