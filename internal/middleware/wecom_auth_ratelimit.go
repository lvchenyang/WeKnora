package middleware

import (
	"net/http"
	"sync"
	"time"

	"github.com/Tencent/WeKnora/internal/ratelimit"
	"github.com/gin-gonic/gin"
)

// A corporate NAT may serve many employees. Keep the three-step WeCom flow
// separate from invitation/registration buckets, with 120 requests/minute/IP.
var (
	wecomAuthLimiterOnce sync.Once
	wecomAuthLimiter     *ratelimit.Limiter
)

func getWeComAuthLimiter() *ratelimit.Limiter {
	wecomAuthLimiterOnce.Do(func() {
		wecomAuthLimiter = ratelimit.New(nil, "wecom:auth:ratelimit:", time.Minute, "")
		go wecomAuthLimiter.StartCleanup(make(chan struct{}))
	})
	return wecomAuthLimiter
}

func WeComAuthRateLimit() gin.HandlerFunc {
	return func(c *gin.Context) {
		ip := c.ClientIP()
		if ip == "" {
			// Empty IP (proxy stripped X-Forwarded-For) maps to a shared
			// bucket rather than bypassing the limiter.
			ip = "_unknown_"
		}
		if !getWeComAuthLimiter().Allow(c.Request.Context(), ip, 120) {
			c.Header("Retry-After", "60")
			c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": "too_many_requests"})
			return
		}
		c.Next()
	}
}