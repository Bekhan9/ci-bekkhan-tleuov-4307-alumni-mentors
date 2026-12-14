import http from 'k6/http';
import {check} from 'k6';
export const options = {
  insecureSkipTLSVerify: __ENV.DEMO_TLS === 'yes',
  stages: [{duration:'30s',target:5},{duration:'2m',target:30},{duration:'3m',target:30},{duration:'30s',target:0}],
};
export default function () {
  check(http.get(__ENV.BASE_URL+'/api/items'),{'items OK': r=>r.status===200});
}
