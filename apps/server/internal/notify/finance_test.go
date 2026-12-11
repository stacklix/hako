package notify

import (
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
)

func TestFinancePushOutboxUsesStableAPNsIdentity(t *testing.T) {
	s, calls := workshopGateway(t)
	s.apns.http = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		data, _ := io.ReadAll(r.Body)
		if !strings.Contains(string(data), `"type":"finance_monitor"`) || !strings.Contains(string(data), `"notificationId":"finance-event"`) {
			t.Error("missing finance deep link")
		}
		return &http.Response{StatusCode: 200, ProtoMajor: 2, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
	})}
	var group sync.WaitGroup
	for range 8 {
		group.Add(1)
		go func() {
			defer group.Done()
			if _, err := s.EnqueueFinance("finance-event", "instrument", "开盘达到监控价", "小于 35", nowMS()); err != nil {
				t.Error(err)
			}
		}()
	}
	group.Wait()
	row, _ := one(s.db, `SELECT count(*) n FROM direct_push`)
	if integer(row, "n") != 1 {
		t.Fatal("outbox forwarding duplicated a push")
	}
	if err := s.drainAPNs(); err != nil {
		t.Fatal(err)
	}
	s.workers.Wait()
	status, _, err := s.FinancePushStatus("finance-event")
	if err != nil || status != "provider_accepted" || calls.Load() != 1 {
		t.Fatal("finance push result", status, err, calls.Load())
	}
	if status, err = s.EnqueueFinance("finance-event", "instrument", "开盘达到监控价", "小于 35", nowMS()); err != nil || status != "provider_accepted" {
		t.Fatal("receipt lost its final status", status, err)
	}
}
