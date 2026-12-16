// GT06 login: 78 78 <len> 01 <8-byte BCD IMEI> ..., or 79 79 <2-byte len> 01 ...
// Returns the IMEI, null when the bytes are not a login, undefined when more are needed.
function parseLogin(buf) {
    if (buf.length < 2) {
        return undefined;
    }

    var off;
    if (buf[0] === 0x78 && buf[1] === 0x78) {
        off = 3;
    } else if (buf[0] === 0x79 && buf[1] === 0x79) {
        off = 4;
    } else {
        return null;
    }

    if (buf.length < off + 9) {
        return undefined;
    }
    if (buf[off] !== 0x01) {
        return null;
    }

    var imei = buf.slice(off + 1, off + 9).toString('hex').substring(1);
    return /^[0-9]{15}$/.test(imei) ? imei : null;
}

// Reads the buffered first packet; the bytes themselves are forwarded untouched.
function preread(s) {
    s.on('upstream', function (data, flags) {
        var imei = parseLogin(data);
        if (imei === undefined && !flags.last && data.length < 64) {
            return;
        }
        s.off('upstream');
        if (imei) {
            s.variables.tracker_imei = imei;
        }
        s.done();
    });
}

// Runs once the session is proxying, so the report never holds the stream back.
function report(s) {
    var imei = s.variables.tracker_imei;
    if (!imei) {
        return;
    }

    ngx.fetch(s.variables.tracker_auth_url, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            'X-Tracker-Proxy-Token': s.variables.tracker_proxy_token,
        },
        body: JSON.stringify({
            imei: imei,
            port: Number(s.variables.server_port),
            at: new Date().toISOString(),
        }),
    })
    .then(function (r) {
        if (!r.ok) {
            s.error('tracker-proxy: report ' + imei + ' got HTTP ' + r.status);
        }
    })
    .catch(function (e) {
        s.error('tracker-proxy: report ' + imei + ' failed: ' + e.message);
    });
}

export default { parseLogin, preread, report };
