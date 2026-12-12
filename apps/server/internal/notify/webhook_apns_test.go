package notify

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestNativeWebhookPayloadAndChannelIsolation(t *testing.T) {
	s, err := New(Config{DataDir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	created := httptest.NewRecorder()
	s.ServeAdmin(created, httptest.NewRequest("POST", "/webhooks", strings.NewReader(`{"name":"Native notifications","apnsEnabled":true}`)))
	if created.Code != 201 {
		t.Fatalf("create: %d %s", created.Code, created.Body.String())
	}
	var hook object
	if err := json.Unmarshal(created.Body.Bytes(), &hook); err != nil {
		t.Fatal(err)
	}
	submit := func(channel string, message any, key string, expected int) object {
		t.Helper()
		body, _ := json.Marshal(object{"channel": channel, "message": message})
		request := httptest.NewRequest("POST", str(hook, "path"), strings.NewReader(string(body)))
		request.SetPathValue("token", str(hook, "token"))
		request.Header.Set("Idempotency-Key", key)
		response := httptest.NewRecorder()
		s.Submit(response, request, "fixture")
		if response.Code != expected {
			t.Fatalf("submit: got %d want %d: %s", response.Code, expected, response.Body.String())
		}
		var result object
		if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	payload := object{
		"aps": object{"alert": object{"title": "Build complete", "subtitle": "Reader", "body": "Version ready"}, "sound": "default", "badge": 2, "thread-id": "builds"},
		"url": "sample-app://items/example", "type": "build_result", "task": object{"id": "example", "flags": []any{true, 2}}, "sequence": json.Number("9007199254740993"),
	}
	first := submit("apns", payload, "task", 202)
	second := submit("apns", payload, "task", 202)
	if first["notificationId"] != second["notificationId"] {
		t.Fatal("replay created another notification")
	}
	row, err := one(s.db, "SELECT apns_payload FROM webhook_requests WHERE id=?", first["notificationId"])
	if err != nil {
		t.Fatal(err)
	}
	var stored object
	decoder := json.NewDecoder(strings.NewReader(str(row, "apns_payload")))
	decoder.UseNumber()
	if err := decoder.Decode(&stored); err != nil {
		t.Fatal(err)
	}
	if stored["notificationId"] != first["notificationId"] {
		t.Fatal("missing gateway receipt identity")
	}
	delete(stored, "notificationId")
	expected, _ := json.Marshal(payload)
	actual, _ := json.Marshal(stored)
	if string(expected) != string(actual) {
		t.Fatalf("native data was rewritten: %s", actual)
	}
	payload["url"] = "sample-app://items/another"
	submit("apns", payload, "task", 409)
	submit("wechat", payload, "", 400)
	submit("apns", object{"type": "text", "text": "old shared format"}, "", 400)
	for _, invalid := range []any{nil, "text", object{}, object{"aps": "text"}, object{"aps": object{}},
		object{"aps": object{"alert": 3}}, object{"aps": object{"alert": ""}}, object{"aps": object{"badge": -1}},
		object{"aps": object{"badge": 1.5}}, object{"aps": object{"sound": false}}, object{"aps": object{"content-available": true}},
		object{"aps": object{"alert": "text"}, "notificationId": "spoofed"}} {
		submit("apns", invalid, "", 400)
	}
	submit("apns", object{"aps": object{"alert": strings.Repeat("x", 4096)}}, "", 422)
	submit("apns", object{"aps": object{"alert": "localized", "content-available": 1}}, "mixed", 202)
	submit("apns", object{"aps": object{"content-available": 1}, "custom": "refresh"}, "background", 202)
	wechat, native, err := parseWebhookMessage("wechat", json.RawMessage(`{"type":"text","text":"WeChat only"}`))
	if err != nil || native != nil || wechat.text != "WeChat only" {
		t.Fatal("WeChat schema changed")
	}
}

func TestNativeAPNsTransportChoosesCorrectPushHeaders(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct{ payload, kind, priority string }{
		{`{"aps":{"alert":"text","content-available":1}}`, "alert", ""},
		{`{"aps":{"badge":0}}`, "alert", ""},
		{`{"aps":{"content-available":1},"custom":"refresh"}`, "background", "5"},
	} {
		client := &apnsClient{key: key, keyID: "fixture", teamID: "fixture", topic: "me.example.app", http: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
			if request.Header.Get("apns-push-type") != test.kind || request.Header.Get("apns-priority") != test.priority {
				t.Fatalf("wrong APNs headers: %v", request.Header)
			}
			body, _ := io.ReadAll(request.Body)
			if string(body) != test.payload {
				t.Fatal("transport changed the native payload")
			}
			return &http.Response{StatusCode: 200, ProtoMajor: 2, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
		})}}
		if _, err := client.send(context.Background(), deliveryID(), "production", "fixture", test.payload, time.Now().Add(time.Hour).UnixMilli()); err != nil {
			t.Fatal(err)
		}
	}
}
