var API = 'https://transport.opendata.ch/v1/';
// Served by nixos_modules/iap.nix.
var HOME_URL = 'https://at-home.home.yawn.io/';
var WEATHER_API = 'https://api.open-meteo.com/v1/forecast';
var SETTINGS_PAGE = '@SETTINGS_PAGE@';

// These match src/c/main.c.
var REQUEST = { trams: 1, temperature: 2 };
var STATUS = { ok: 0, noStop: 1, fetchFailed: 2 };
var MAX_DEPARTURES = 8;
var LINE_BYTES = 9;

var BOARD_MAX_AGE_MS = 55 * 1000;
var WEATHER_MAX_AGE_MS = 20 * 60 * 1000;
var LOCATION_MAX_AGE_MS = 60 * 60 * 1000;
var REQUEST_TIMEOUT_MS = 10 * 1000;

// Departures by station ID.
var boards = {};
var isRefreshing = false;
// Whether to show the departures on the watch whatever the time.
var isShowWanted = false;

function load(key) {
  return JSON.parse(localStorage.getItem(key) || 'null');
}

function store(key, value) {
  localStorage.setItem(key, JSON.stringify(value));
}

function send(message) {
  Pebble.sendAppMessage(message, null, function (e) {
    console.log('Sending to the watch: ' + JSON.stringify(e));
  });
}

// Calls back with the response's text, or null if there wasn't one.
function get(url, callback) {
  var isDone = false;
  function finish(text) {
    if (!isDone) {
      isDone = true;
      callback(text);
    }
  }
  var request = new XMLHttpRequest();
  request.onload = function () {
    finish(request.status === 200 ? request.responseText : null);
  };
  request.onerror = function () {
    finish(null);
  };
  request.open('GET', url);
  request.send();
  // There's no request.timeout on iOS.
  setTimeout(function () {
    finish(null);
  }, REQUEST_TIMEOUT_MS);
}

function checkHome(callback) {
  get(HOME_URL + '?' + Date.now(), function (text) {
    callback(text === 'yes');
  });
}

// Trams and buses go by their number alone.
function lineName(entry) {
  return /^[TB]$/.test(entry.category) ? entry.number : entry.category + entry.number;
}

function findRoute(entry, routes) {
  return routes.filter(function (route) {
    return (
      lineName(entry) === route.line &&
      entry.passList[1] &&
      entry.passList[1].station.id === route.next
    );
  })[0];
}

// The settings hold ways to work: the usual stop, then an alternative that's
// only worth showing when it's faster. Cancelled departures aren't listed.
function parseDepartures(text, way, isAlternative) {
  var departures = [];
  JSON.parse(text).stationboard.forEach(function (entry) {
    var route = findRoute(entry, way.routes);
    var off =
      route &&
      entry.passList.filter(function (stop) {
        return stop.station.id === route.off;
      })[0];
    // Some trips end before the stop to get off at.
    if (!off || !off.arrivalTimestamp) {
      return;
    }
    var delay = entry.stop.delay || 0;
    var delayAtOff = off.delay === null ? delay : off.delay;
    departures.push({
      time: entry.stop.departureTimestamp + delay * 60,
      atWork: off.arrivalTimestamp + (delayAtOff + route.walk) * 60,
      walkSeconds: way.walk * 60,
      isAlternative: isAlternative,
      line: route.line,
    });
  });
  return departures
    .sort(function (a, b) {
      return a.time - b.time;
    })
    .slice(0, MAX_DEPARTURES);
}

function updateBoard(way, isAlternative, callback) {
  var board = boards[way.station.id];
  if (board && Date.now() - board.fetchedAt < BOARD_MAX_AGE_MS) {
    callback();
    return;
  }
  var fields = [
    'category',
    'number',
    'stop/departureTimestamp',
    'stop/delay',
    'passList/station/id',
    'passList/arrivalTimestamp',
    'passList/delay',
  ];
  var url =
    API +
    'stationboard?limit=60&id=' +
    encodeURIComponent(way.station.id) +
    fields
      .map(function (field) {
        return '&fields[]=stationboard/' + field;
      })
      .join('');
  get(url, function (text) {
    try {
      boards[way.station.id] = {
        departures: parseDepartures(text, way, isAlternative),
        fetchedAt: Date.now(),
      };
    } catch (e) {
      console.log('Parsing departures: ' + e);
    }
    callback();
  });
}

// NUL-terminated UTF-8, cut to fit without splitting a character.
function stringBytes(text, size) {
  var encoded = unescape(encodeURIComponent(text));
  while (encoded.length > size - 1) {
    text = text.slice(0, -1);
    encoded = unescape(encodeURIComponent(text));
  }
  var bytes = [];
  for (var i = 0; i < size; i++) {
    bytes.push(i < encoded.length ? encoded.charCodeAt(i) : 0);
  }
  return bytes;
}

function littleEndian(value, size) {
  var bytes = [];
  for (var i = 0; i < size; i++) {
    bytes.push((value >> (8 * i)) & 0xff);
  }
  return bytes;
}

function departureBytes(departure) {
  return littleEndian(departure.time, 4)
    .concat(littleEndian(departure.atWork, 4))
    .concat(littleEndian(departure.walkSeconds, 2))
    .concat(littleEndian(departure.isAlternative ? 1 : 0, 1))
    .concat(stringBytes(departure.line, LINE_BYTES));
}

function refreshTrams() {
  if (isRefreshing) {
    return;
  }
  isRefreshing = true;
  var settings = load('settings');
  var ways = settings ? settings.ways : [];
  var message = {};
  var pending = 1 + ways.length;

  function finishOne() {
    if (--pending > 0) {
      return;
    }
    isRefreshing = false;
    if (!settings) {
      message.STATUS = STATUS.noStop;
    } else if (!boards[ways[0].station.id]) {
      message.STATUS = STATUS.fetchFailed;
    } else {
      message.STATUS = STATUS.ok;
      var bytes = [];
      ways.forEach(function (way) {
        var board = boards[way.station.id];
        (board ? board.departures : []).forEach(function (departure) {
          bytes = bytes.concat(departureBytes(departure));
        });
      });
      // An empty array can't be sent.
      message.DEPARTURES = bytes.length > 0 ? bytes : [0];
    }
    if (isShowWanted) {
      isShowWanted = false;
      message.SHOW = 1;
    }
    send(message);
  }

  checkHome(function (isHome) {
    message.IS_HOME = isHome ? 1 : 0;
    finishOne();
  });
  ways.forEach(function (way, i) {
    updateBoard(way, i > 0, finishOne);
  });
}

// Calls back with the last known place if the phone won't say where it is, or
// null if it never has.
function locate(callback) {
  navigator.geolocation.getCurrentPosition(
    function (position) {
      // To about 1 km, which is as fine as the weather model goes.
      var place = {
        latitude: position.coords.latitude.toFixed(2),
        longitude: position.coords.longitude.toFixed(2),
      };
      store('place', place);
      callback(place);
    },
    function (e) {
      console.log('Locating: ' + JSON.stringify(e));
      callback(load('place'));
    },
    { maximumAge: LOCATION_MAX_AGE_MS, timeout: REQUEST_TIMEOUT_MS }
  );
}

function refreshTemperature() {
  var weather = load('weather');
  if (weather && Date.now() - weather.fetchedAt < WEATHER_MAX_AGE_MS) {
    send({ TEMPERATURE: weather.temperature });
    return;
  }
  locate(function (place) {
    if (!place) {
      return;
    }
    var url =
      WEATHER_API +
      '?current=temperature_2m&latitude=' +
      place.latitude +
      '&longitude=' +
      place.longitude;
    get(url, function (text) {
      try {
        var temperature = Math.round(JSON.parse(text).current.temperature_2m);
        store('weather', { temperature: temperature, fetchedAt: Date.now() });
        send({ TEMPERATURE: temperature });
      } catch (e) {
        console.log('Parsing the weather: ' + e);
      }
    });
  });
}

Pebble.addEventListener('ready', function () {
  refreshTrams();
  refreshTemperature();
});

Pebble.addEventListener('appmessage', function (e) {
  if (e.payload.REQUEST & REQUEST.trams) {
    refreshTrams();
  }
  if (e.payload.REQUEST & REQUEST.temperature) {
    refreshTemperature();
  }
});

Pebble.addEventListener('showConfiguration', function () {
  // "<" would let a stop's name close the page's script element.
  var settings = JSON.stringify(load('settings')).replace(/</g, '\\u003c');
  var page = SETTINGS_PAGE.split('"@SETTINGS@"').join(settings);
  Pebble.openURL('data:text/html;charset=utf-8,' + encodeURIComponent(page));
});

Pebble.addEventListener('webviewclosed', function (e) {
  if (!e.response) {
    return;
  }
  store('settings', JSON.parse(decodeURIComponent(e.response)));
  boards = {};
  isShowWanted = true;
  refreshTrams();
});
