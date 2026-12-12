package notify

import (
	"encoding/json"
	"io"
	"math"
	"strings"
)

// The channel selects the message schema. Apple payloads and WeChat messages
// are decoded independently; application custom data remains opaque.
func parseWebhookMessage(channel string, raw json.RawMessage) (notification, object, error) {
	if channel == "wechat" {
		var input messageInput
		if err := decodeJSON(strings.NewReader(string(raw)), &input); err != nil {
			return notification{}, nil, err
		}
		message, err := parseMessage(input)
		return message, nil, err
	}
	if channel != "apns" {
		return notification{}, nil, invalid("不支持的通知渠道")
	}
	var payload object
	decoder := json.NewDecoder(strings.NewReader(string(raw)))
	decoder.UseNumber()
	if err := decoder.Decode(&payload); err != nil || payload == nil {
		return notification{}, nil, invalid("APNs message 必须为包含 aps 的原生 JSON 对象")
	}
	if decoder.Decode(new(any)) != io.EOF {
		return notification{}, nil, invalid("APNs message 必须为单个 JSON 对象")
	}
	if _, exists := payload["notificationId"]; exists {
		return notification{}, nil, invalid("notificationId 由通知网关生成，不能由调用方指定")
	}
	aps, ok := payload["aps"].(map[string]any)
	if !ok || len(aps) == 0 {
		return notification{}, nil, invalid("APNs message.aps 必须为非空对象")
	}
	var preview []string
	if alert, exists := aps["alert"]; exists {
		switch value := alert.(type) {
		case string:
			if value == "" {
				return notification{}, nil, invalid("aps.alert 不能为空")
			}
			preview = append(preview, value)
		case map[string]any:
			if len(value) == 0 {
				return notification{}, nil, invalid("aps.alert 不能为空")
			}
			for _, field := range []string{"title", "subtitle", "body"} {
				if raw, exists := value[field]; exists {
					text, ok := raw.(string)
					if !ok {
						return notification{}, nil, invalid("aps.alert." + field + " 必须为字符串")
					}
					if text != "" {
						preview = append(preview, text)
					}
				}
			}
		default:
			return notification{}, nil, invalid("aps.alert 必须为字符串或对象")
		}
	}
	if badge, exists := aps["badge"]; exists {
		number, ok := badge.(json.Number)
		value, err := number.Float64()
		if !ok || err != nil || value < 0 || value > math.MaxInt32 || math.Trunc(value) != value {
			return notification{}, nil, invalid("aps.badge 必须为非负整数")
		}
	}
	if sound, exists := aps["sound"]; exists {
		switch sound.(type) {
		case string, map[string]any:
		default:
			return notification{}, nil, invalid("aps.sound 必须为字符串或对象")
		}
	}
	for _, field := range []string{"content-available", "mutable-content"} {
		if value, exists := aps[field]; exists && !apnsOne(value) {
			return notification{}, nil, invalid("aps." + field + " 必须为 1")
		}
	}
	_, alert := aps["alert"]
	_, sound := aps["sound"]
	_, badge := aps["badge"]
	if !alert && !sound && !badge && !apnsOne(aps["content-available"]) {
		return notification{}, nil, invalid("aps 需包含 alert、sound、badge 或 content-available")
	}
	text := strings.Join(preview, "\n")
	if text == "" {
		text = "[Apple Push]"
	}
	return notification{kind: "text", text: text}, payload, nil
}

func apnsOne(value any) bool {
	number, ok := value.(json.Number)
	parsed, err := number.Float64()
	return ok && err == nil && parsed == 1
}

func encodeNativeAPNs(input object, notificationID string) (string, error) {
	payload := make(object, len(input)+1)
	for key, value := range input {
		payload[key] = value
	}
	payload["notificationId"] = notificationID
	data, err := marshalPayload(payload)
	if err != nil {
		return "", err
	}
	if len(data) > 4096 {
		return "", problem(422, "APNS_PAYLOAD_TOO_LARGE", "Apple Push 消息超过 4096 字节")
	}
	return string(data), nil
}

func backgroundAPNs(payload string) bool {
	var input struct {
		APS map[string]any `json:"aps"`
	}
	if json.Unmarshal([]byte(payload), &input) != nil {
		return false
	}
	aps := input.APS
	_, alert := aps["alert"]
	_, sound := aps["sound"]
	_, badge := aps["badge"]
	return !alert && !sound && !badge && aps["content-available"] == float64(1)
}
