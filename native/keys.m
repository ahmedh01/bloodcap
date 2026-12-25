// Shortcuts that work in any app while recording. Hot keys need no permission, unlike watching the keyboard.
#import "common.h"
#include <Carbon/Carbon.h>

static const OSType KEYS_TAG = 'BlCp';
static EventHandlerRef g_keysHandler;
static EventHotKeyRef g_keys[3];
static uint32_t g_presses[8]; // main thread only
static int g_pressCount;

static OSStatus OnKey(EventHandlerCallRef next, EventRef e, void *ctx) {
  EventHotKeyID k;
  if (GetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof k, NULL, &k) != noErr || k.signature != KEYS_TAG) return eventNotHandledErr;
  if (g_pressCount < 8) g_presses[g_pressCount++] = k.id;
  return noErr;
}

void bs_keys_off(void) {
  for (int i = 0; i < 3; i++) if (g_keys[i]) { UnregisterEventHotKey(g_keys[i]); g_keys[i] = NULL; }
  g_pressCount = 0;
}

uint32_t bs_keys_on(void) {
  bs_keys_off();
  if (!g_keysHandler) {
    EventTypeSpec t = { kEventClassKeyboard, kEventHotKeyPressed };
    if (InstallApplicationEventHandler(OnKey, 1, &t, NULL, &g_keysHandler) != noErr) return 0;
  }
  const UInt32 codes[3] = { kVK_ANSI_P, kVK_ANSI_S, kVK_ANSI_R };
  for (UInt32 i = 0; i < 3; i++) {
    EventHotKeyID id = { KEYS_TAG, i + 1 };
    if (RegisterEventHotKey(codes[i], controlKey | optionKey | cmdKey, id, GetApplicationEventTarget(), 0, &g_keys[i]) != noErr) { bs_keys_off(); return 0; }
  }
  return 1;
}

uint32_t bs_keys_next(void) {
  if (!g_pressCount) return 0;
  uint32_t k = g_presses[0];
  memmove(g_presses, g_presses + 1, sizeof(uint32_t) * --g_pressCount);
  return k;
}
