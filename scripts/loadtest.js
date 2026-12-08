// k6 load test for traffic_pattern = steady: ramp up, hold a constant load, ramp down.
//   k6 run -e BASE_URL=https://<alb-dns> scripts/loadtest.js
import http from "k6/http";
import { check, sleep } from "k6";

export const options = {
  insecureSkipTLSVerify: true, // self-signed certificate on the ALB
  stages: [
    { duration: "2m", target: 40 }, // ramp up
    { duration: "8m", target: 40 }, // steady plateau -> HPA scales out at 70 % CPU
    { duration: "2m", target: 0 }, // load gone -> HPA (and later the ASG) scale back in
  ],
  thresholds: { http_req_failed: ["rate<0.01"], http_req_duration: ["p(95)<1000"] },
};

const BASE = __ENV.BASE_URL;
const JSON_HDR = { headers: { "content-type": "application/json" } };

export default function () {
  const list = http.get(`${BASE}/api/items?limit=50`);
  check(list, { "list 200": (r) => r.status === 200 });
  if (Math.random() < 0.2) {
    const body = JSON.stringify({ title: `Pitch ${__VU}-${__ITER}`, description: "k6 steady load".repeat(20) });
    check(http.post(`${BASE}/api/items`, body, JSON_HDR), { "create 201": (r) => r.status === 201 });
  }
  check(http.get(`${BASE}/`), { "home 200": (r) => r.status === 200 });
  sleep(0.1);
}
