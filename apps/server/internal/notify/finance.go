package notify

import (
	"crypto/sha256"
	"database/sql"
	"fmt"
)

func financePushID(eventID string) string {
	h := sha256.Sum256([]byte("hako-finance-monitor/v1\n" + eventID))
	h[6], h[8] = (h[6]&0x0f)|0x50, (h[8]&0x3f)|0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", h[:4], h[4:6], h[6:8], h[8:10], h[10:16])
}

// Stable IDs bridge the finance outbox and the existing APNs queue without
// claiming that two separate SQLite databases share a transaction.
func (s *Service) EnqueueFinance(eventID, instrumentID, title, body string, created int64) (string, error) {
	if eventID == "" || len(eventID) > 80 || len(title) > 240 || len(body) > 2000 {
		return "", invalid("无效的金融监控通知")
	}
	id := financePushID(eventID)
	payload, err := marshalPayload(object{"aps": object{"alert": object{"title": title, "body": body}, "sound": "default", "thread-id": "finance-monitor"}, "type": "finance_monitor", "notificationId": eventID, "instrumentId": instrumentID})
	if err != nil || len(payload) > 4096 {
		return "", invalid("金融通知超过大小限制")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	status := "queued"
	err = transact(s.db, func(tx *sql.Tx) error {
		previous, e := one(tx, "SELECT status FROM direct_push WHERE id=?", id)
		if e != nil {
			return e
		}
		if previous != nil {
			status = str(previous, "status")
			return nil
		}
		device, e := currentDevice(tx)
		if e != nil {
			return e
		}
		code, detail := "", ""
		switch {
		case created < nowMS()-15*60_000:
			status, code, detail = "suppressed", "FINANCE_EXPIRED", "监控通知超过 15 分钟，保留通知历史并跳过陈旧推送"
		case str(device, "status") != "active":
			status, code, detail = "failed", "APNS_DEVICE_UNAVAILABLE", "接收设备未登记或已失效"
		case s.apns == nil:
			status, code, detail = "failed", "APNS_NOT_CONFIGURED", "服务器尚未配置 APNs"
		}
		return exec(tx, `INSERT INTO direct_push(id,target_id,target_name,payload,status,code,error,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)`, id, str(device, "id"), str(device, "name"), string(payload), status, code, detail, created, nowMS())
	})
	if err == nil {
		s.changed()
	}
	return status, err
}
func (s *Service) FinancePushStatus(eventID string) (string, string, error) {
	r, err := one(s.db, `SELECT status,error FROM direct_push WHERE id=?`, financePushID(eventID))
	if err != nil {
		return "", "", err
	}
	if r == nil {
		return "", "", nil
	}
	return str(r, "status"), str(r, "error"), nil
}
