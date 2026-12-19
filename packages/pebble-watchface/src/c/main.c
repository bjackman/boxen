#include <pebble.h>

// The countdown runs in this part of weekdays.
#define START_HOUR 5
#define END_HOUR 12
#define UP_STEPS 50
#define UP_WINDOW_MINUTES 10
// Long enough to ride out the phone dropping off the wifi.
#define HIDE_AFTER_MINUTES 5
#define GIVE_UP_AFTER_MINUTES 30

// Two flicks of the wrist show or hide the trams. One flick can report several
// taps.
#define FLICK_MIN_GAP_MS 400
#define FLICK_MAX_GAP_MS 2000
#define SHOW_SECONDS (10 * SECONDS_PER_MINUTE)

#define TEMPERATURE_POLL_MINUTES 30
#define TEMPERATURE_MAX_AGE_SECONDS (90 * SECONDS_PER_MINUTE)

// For each of two stops.
#define MAX_DEPARTURES 16

// These match src/pkjs/index.js.
enum { REQUEST_TRAMS = 1, REQUEST_TEMPERATURE = 2 };
typedef enum { STATUS_OK, STATUS_NO_STOP, STATUS_FETCH_FAILED, STATUS_LOADING } Status;
typedef struct __attribute__((__packed__)) {
  uint32_t time;
  uint32_t at_work;
  uint16_t walk_seconds;
  uint8_t is_alternative;
  char line[9];
} Departure;

// Stored because opening any app ends the watchface.
#define STORAGE_TODAY 1
typedef struct {
  int32_t day;
  bool is_up;
  bool has_been_home;
  bool is_dismissed;
  // Since the phone was last known to be at home, or since getting up.
  uint8_t minutes_away;
} Today;

static Window *s_window;
static Layer *s_layer;

static Today s_today;
static HealthValue s_steps[UP_WINDOW_MINUTES];
static int s_step_samples;

static Departure s_departures[MAX_DEPARTURES];
static int s_num_departures;
static Status s_status = STATUS_LOADING;
// Asked for, whatever the time and wherever the phone is.
static time_t s_shown_until;
static int64_t s_flicked_at_ms;

static int s_temperature;
static time_t s_temperature_at;

static bool prv_is_morning(const struct tm *now) {
  const bool is_weekend = now->tm_wday == 0 || now->tm_wday == 6;
  return !is_weekend && now->tm_hour >= START_HOUR && now->tm_hour < END_HOUR;
}

// Steps rather than HealthActivitySleep, which reads as awake when the watch
// spent the night on its charger. Sampled here because health_service_sum()
// averages over the whole day.
static bool prv_has_walked(void) {
  const HealthValue steps = health_service_sum_today(HealthMetricStepCount);
  if (s_step_samples == 0) {
    for (int i = 0; i < UP_WINDOW_MINUTES; i++) {
      s_steps[i] = steps;
    }
  }
  HealthValue *oldest = &s_steps[s_step_samples++ % UP_WINDOW_MINUTES];
  const bool has_walked = steps - *oldest >= UP_STEPS;
  *oldest = steps;
  return has_walked;
}

static bool prv_is_countdown_on(const struct tm *now) {
  return prv_is_morning(now) && s_today.is_up && !s_today.is_dismissed &&
         s_today.minutes_away < GIVE_UP_AFTER_MINUTES;
}

static bool prv_shows_trams(time_t now) {
  if (s_status == STATUS_NO_STOP || now < s_shown_until) {
    return true;
  }
  return prv_is_countdown_on(localtime(&now)) && s_today.has_been_home &&
         s_today.minutes_away < HIDE_AFTER_MINUTES;
}

static void prv_draw_line(GContext *ctx, const char *text, const char *font_key, int height,
                          int *y) {
  graphics_draw_text(ctx, text, fonts_get_system_font(font_key),
                     GRect(0, *y, layer_get_bounds(s_layer).size.w, height),
                     GTextOverflowModeTrailingEllipsis, GTextAlignmentCenter, NULL);
  *y += height;
}

static const char *prv_message(void) {
  switch (s_status) {
    case STATUS_NO_STOP:
      return "Pick a stop in the settings on your phone";
    case STATUS_FETCH_FAILED:
      return "Can't get departures";
    case STATUS_LOADING:
      return "Loading";
    default:
      return "No departures";
  }
}

static bool prv_can_catch(const Departure *departure, time_t now) {
  return (time_t)departure->time - now >= departure->walk_seconds;
}

// The first to get to work of the usual departures or of the alternatives.
static const Departure *prv_fastest(bool is_alternative, time_t now) {
  const Departure *fastest = NULL;
  for (int i = 0; i < s_num_departures; i++) {
    const Departure *departure = &s_departures[i];
    if (departure->is_alternative == is_alternative && prv_can_catch(departure, now) &&
        (!fastest || departure->at_work < fastest->at_work)) {
      fastest = departure;
    }
  }
  return fastest;
}

static void prv_format_time(char *text, size_t size, time_t time) {
  strftime(text, size, clock_is_24h_style() ? "%H:%M" : "%I:%M", localtime(&time));
}

static void prv_format_date(char *text, size_t size, time_t now) {
  const struct tm *date = localtime(&now);
  char month[8];
  strftime(month, sizeof(month), "%b", date);
  if (s_temperature_at && now - s_temperature_at < TEMPERATURE_MAX_AGE_SECONDS) {
    snprintf(text, size, "%d %s   %d°C", date->tm_mday, month, s_temperature);
  } else {
    snprintf(text, size, "%d %s", date->tm_mday, month);
  }
}

static void prv_draw_trams(GContext *ctx, time_t now, int y) {
  const GRect bounds = layer_get_bounds(s_layer);

  // Departures are to the minute, so count in whole ones.
  now -= now % SECONDS_PER_MINUTE;

  const Departure *usual = prv_fastest(false, now);
  const Departure *alternative = prv_fastest(true, now);
  const bool use_alternative = alternative && (!usual || alternative->at_work < usual->at_work);
  const Departure *best = use_alternative ? alternative : usual;
  if (!best) {
    graphics_draw_text(ctx, prv_message(), fonts_get_system_font(FONT_KEY_GOTHIC_24_BOLD),
                       GRect(6, y, bounds.size.w - 12, bounds.size.h - y),
                       GTextOverflowModeWordWrap, GTextAlignmentCenter, NULL);
    return;
  }

  char text[32];
  char at_work[8];
  const int minutes = ((time_t)best->time - now) / SECONDS_PER_MINUTE;
  const int leave_in = ((time_t)best->time - now - best->walk_seconds) / SECONDS_PER_MINUTE;
  if (!use_alternative) {
    snprintf(text, sizeof(text), "%s: %d min", best->line, minutes);
  } else if (leave_in > 0) {
    snprintf(text, sizeof(text), "%s: walk in %d", best->line, leave_in);
  } else {
    snprintf(text, sizeof(text), "%s: walk now", best->line);
  }
  prv_draw_line(ctx, text, FONT_KEY_GOTHIC_28_BOLD, 34, &y);
  prv_format_time(at_work, sizeof(at_work), best->at_work);
  snprintf(text, sizeof(text), "at work %s", at_work);
  prv_draw_line(ctx, text, FONT_KEY_GOTHIC_24_BOLD, 28, &y);

  const int line_height = 28;
  for (int i = 0; i < s_num_departures && y + line_height <= bounds.size.h; i++) {
    const Departure *departure = &s_departures[i];
    if (departure == best || departure->is_alternative || !prv_can_catch(departure, now)) {
      continue;
    }
    prv_format_time(at_work, sizeof(at_work), departure->at_work);
    snprintf(text, sizeof(text), "%d min  %s, work %s",
             (int)(((time_t)departure->time - now) / SECONDS_PER_MINUTE), departure->line, at_work);
    prv_draw_line(ctx, text, FONT_KEY_GOTHIC_24, line_height, &y);
  }
}

static void prv_draw(Layer *layer, GContext *ctx) {
  const GRect bounds = layer_get_bounds(layer);
  const int clock_height = 66;
  const int date_height = 34;
  graphics_context_set_text_color(ctx, GColorBlack);

  const time_t now = time(NULL);
  const bool shows_trams = prv_shows_trams(now);
  int y = shows_trams ? 2 : (bounds.size.h - clock_height - date_height) / 2;
  char text[32];
  prv_format_time(text, sizeof(text), now);
  prv_draw_line(ctx, text, FONT_KEY_LECO_60_NUMBERS_AM_PM, clock_height, &y);
  prv_format_date(text, sizeof(text), now);
  prv_draw_line(ctx, text, FONT_KEY_GOTHIC_28_BOLD, date_height, &y);
  if (shows_trams) {
    prv_draw_trams(ctx, now, y);
  }
}

static void prv_received(DictionaryIterator *iter, void *context) {
  const time_t now = time(NULL);
  const Tuple *temperature = dict_find(iter, MESSAGE_KEY_TEMPERATURE);
  if (temperature) {
    s_temperature = temperature->value->int32;
    s_temperature_at = now;
  }
  const Tuple *status = dict_find(iter, MESSAGE_KEY_STATUS);
  if (status) {
    s_status = status->value->int32;
  }
  const Tuple *departures = dict_find(iter, MESSAGE_KEY_DEPARTURES);
  if (departures) {
    const size_t length = departures->length < sizeof(s_departures) ? departures->length
                                                                    : sizeof(s_departures);
    memcpy(s_departures, departures->value->data, length);
    s_num_departures = length / sizeof(Departure);
    for (int i = 0; i < s_num_departures; i++) {
      s_departures[i].line[sizeof(s_departures[i].line) - 1] = '\0';
    }
  }
  if (dict_find(iter, MESSAGE_KEY_SHOW)) {
    s_shown_until = now + SHOW_SECONDS;
  }
  const Tuple *is_home = dict_find(iter, MESSAGE_KEY_IS_HOME);
  if (is_home && is_home->value->int32 && prv_is_countdown_on(localtime(&now))) {
    s_today.has_been_home = true;
    s_today.minutes_away = 0;
  }
  layer_mark_dirty(s_layer);
}

// The watch drives the polling because iOS suspends the phone's side of the
// app between messages.
static void prv_request(uint8_t wanted) {
  DictionaryIterator *iter;
  if (app_message_outbox_begin(&iter) == APP_MSG_OK) {
    dict_write_uint8(iter, MESSAGE_KEY_REQUEST, wanted);
    app_message_outbox_send();
  }
}

static void prv_toggle_trams(void) {
  const time_t now = time(NULL);
  s_today.is_dismissed = prv_shows_trams(now);
  if (s_today.is_dismissed) {
    s_shown_until = 0;
  } else {
    s_shown_until = now + SHOW_SECONDS;
    s_status = STATUS_LOADING;
    prv_request(REQUEST_TRAMS);
  }
  layer_mark_dirty(s_layer);
}

static void prv_tapped(AccelAxisType axis, int32_t direction) {
  time_t seconds;
  const uint16_t ms = time_ms(&seconds, NULL);
  const int64_t now_ms = (int64_t)seconds * 1000 + ms;
  const int64_t gap_ms = now_ms - s_flicked_at_ms;
  if (gap_ms >= 0 && gap_ms < FLICK_MIN_GAP_MS) {
    return;
  }
  if (gap_ms < 0 || gap_ms > FLICK_MAX_GAP_MS || s_status == STATUS_NO_STOP) {
    s_flicked_at_ms = now_ms;
    return;
  }
  s_flicked_at_ms = 0;
  prv_toggle_trams();
}

static void prv_tick(struct tm *now, TimeUnits changed) {
  if (s_today.day != now->tm_yday) {
    s_today = (Today){.day = now->tm_yday};
  }
  if (!prv_is_morning(now)) {
    s_step_samples = 0;
  } else if (!s_today.is_up) {
    s_today.is_up = prv_has_walked();
  } else if (s_today.minutes_away < GIVE_UP_AFTER_MINUTES) {
    s_today.minutes_away++;
  }

  const uint8_t wanted =
      (prv_is_countdown_on(now) || time(NULL) < s_shown_until ? REQUEST_TRAMS : 0) |
      (now->tm_min % TEMPERATURE_POLL_MINUTES == 0 ? REQUEST_TEMPERATURE : 0);
  if (wanted) {
    prv_request(wanted);
  }
  layer_mark_dirty(s_layer);
}

static void prv_window_load(Window *window) {
  Layer *root = window_get_root_layer(window);
  s_layer = layer_create(layer_get_bounds(root));
  layer_set_update_proc(s_layer, prv_draw);
  layer_add_child(root, s_layer);
}

static void prv_window_unload(Window *window) {
  layer_destroy(s_layer);
}

int main(void) {
  persist_read_data(STORAGE_TODAY, &s_today, sizeof(s_today));

  s_window = window_create();
  window_set_window_handlers(s_window, (WindowHandlers){
                                           .load = prv_window_load,
                                           .unload = prv_window_unload,
                                       });
  window_stack_push(s_window, false);
  app_message_register_inbox_received(prv_received);
  app_message_open(sizeof(s_departures) + 64, 64);
  const time_t now = time(NULL);
  prv_tick(localtime(&now), MINUTE_UNIT);
  tick_timer_service_subscribe(MINUTE_UNIT, prv_tick);
  accel_tap_service_subscribe(prv_tapped);

  app_event_loop();

  persist_write_data(STORAGE_TODAY, &s_today, sizeof(s_today));
  window_destroy(s_window);
}
