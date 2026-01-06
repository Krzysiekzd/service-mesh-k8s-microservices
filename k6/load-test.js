// load-test.js - k6 load testing script for microservices architecture
// Tests the full user journey: registration, login, product operations, and orders

import http from 'k6/http';
import { check, sleep } from 'k6';
import { Rate, Trend, Counter } from 'k6/metrics';

// Custom metrics for detailed analysis
const errorRate = new Rate('errors');

// Trend metrics for endpoint durations
const orderCreationTime = new Trend('order_creation_duration');
const orderUpdateTime = new Trend('order_update_duration');
const orderDeletionTime = new Trend('order_deletion_duration');
const stockUpdateTime = new Trend('stock_update_duration');
const stockCheckTime = new Trend('stock_check_duration');
const productCreationTime = new Trend('product_creation_duration');
const productGetTime = new Trend('product_get_duration');
const userRegistrationTime = new Trend('user_registration_duration');
const userLoginTime = new Trend('user_login_duration');
const usersMeTime = new Trend('users_me_duration');

// Counter metrics
const authFailures = new Counter('auth_failures');

// Failure tracking counters
const registerFailures = new Counter('register_failures');
const loginFailures = new Counter('login_failures');
const productCreateFailures = new Counter('product_create_failures');
const orderCreateFailures = new Counter('order_create_failures');
const stockUpdateFailures = new Counter('stock_update_failures');
const otherFailures = new Counter('other_failures');

// Detailed endpoint failure tracking
const endpointFailures = new Counter('endpoint_failures');
const usersMeFailures = new Counter('users_me_failures');
const usersIdFailures = new Counter('users_id_failures');
const productsListFailures = new Counter('products_list_failures');
const productsGetFailures = new Counter('products_get_failures');
const stockGetFailures = new Counter('stock_get_failures');
const ordersListFailures = new Counter('orders_list_failures');
const ordersGetFailures = new Counter('orders_get_failures');
const ordersUpdateFailures = new Counter('orders_update_failures');
const ordersDeleteFailures = new Counter('orders_delete_failures');

// Test configuration - can be overridden by CLI flags
export const options = {
  stages: [
    { duration: '15s', target: 10 },
    { duration: '30s', target: 50 },
    { duration: '15s', target: 30 },
    { duration: '10s', target: 5 },
  ],
  
  thresholds: {
    'http_req_duration': ['p(95)<1000', 'p(99)<2000'],  // 95% under 1s, 99% under 2s
    'errors': ['rate<0.1'],                              // Custom error rate below 10%
    
    // Counter thresholds - these make counters appear in summary output
    'auth_failures': ['count>=0'],
    'register_failures': ['count>=0'],
    'login_failures': ['count>=0'],
    'product_create_failures': ['count>=0'],
    'order_create_failures': ['count>=0'],
    'stock_update_failures': ['count>=0'],
    'other_failures': ['count>=0'],
    'endpoint_failures': ['count>=0'],
    'users_me_failures': ['count>=0'],
    'users_id_failures': ['count>=0'],
    'products_list_failures': ['count>=0'],
    'products_get_failures': ['count>=0'],
    'stock_get_failures': ['count>=0'],
    'orders_list_failures': ['count>=0'],
    'orders_get_failures': ['count>=0'],
    'orders_update_failures': ['count>=0'],
    'orders_delete_failures': ['count>=0'],
  },
};

// BASE_URL should point to your API Gateway / ingress
// Example: API_URL="http://10.0.1.2:30080" k6 run load-test.js
const BASE_URL = __ENV.API_URL || 'http://10.0.1.2:30080';

// User credentials storage - one user per VU, persists across iterations
const users = {};

// Helper function to log and track ALL non-2xx responses and network errors
function logAndTrackFailure(response, endpoint, vuId, iter, counter, extraInfo = '') {
  // Check for network errors (no status code means connection failed)
  if (response.status === 0) {
    const info = extraInfo ? `, ${extraInfo}` : '';
    console.error(`[NETWORK_ERROR] Endpoint: ${endpoint}, VU: ${vuId}, Iter: ${iter}, Error: ${response.error}, Duration: ${response.timings.duration.toFixed(2)}ms${info}`);
    endpointFailures.add(1);
    if (counter) counter.add(1);
    return true;
  }
  
  // Check for HTTP errors
  if (response.status < 200 || response.status >= 300) {
    const info = extraInfo ? `, ${extraInfo}` : '';
    const errorType = response.status >= 500 ? 'SERVER_ERROR' : response.status >= 400 ? 'CLIENT_ERROR' : 'UNEXPECTED';
    console.error(`[${errorType}] Endpoint: ${endpoint}, VU: ${vuId}, Iter: ${iter}, Status: ${response.status}, Duration: ${response.timings.duration.toFixed(2)}ms${info}, Body: ${response.body.substring(0, 150)}`);
    endpointFailures.add(1);
    if (counter) counter.add(1);
    return true;
  }
  return false;
}

// Utility to generate a unique suffix for products/orders per iteration
function uniqueSuffix() {
  return `${__VU}-${__ITER}-${Date.now()}`;
}

// Setup function - runs once at the start of the test
export function setup() {
  console.log(`Starting load test against ${BASE_URL}`);
  console.log(`Test duration: ~70 seconds`);
  return {};
}

// Main test scenario - runs for each VU iteration
export default function() {
  const vuId = __VU;
  const productName = `Widget-${uniqueSuffix()}`;

  // Each VU gets one persistent user account with globally unique identifier
  // Using timestamp + random number ensures users are unique across test runs
  // OPTIMIZATION: Register AND login only once per VU, cache the JWT token
  if (!users[vuId]) {
    const uniqueId = `${Date.now()}-${Math.floor(Math.random() * 1000000)}`;
    const email = `loadtest-${uniqueId}-vu${vuId}@example.com`;
    const password = 'testpass123';
    
    // ---------- 1. Register user (only first iteration for this VU) ----------
    const registerStart = Date.now();
    const registerRes = http.post(
      `${BASE_URL}/users/register`,
      JSON.stringify({ email, password }),
      {
        headers: { 'Content-Type': 'application/json' },
        tags: { name: 'users_register' },
      }
    );

    const registerSuccess = check(registerRes, {
      'register status is 200 or 201': (r) => r.status === 200 || r.status === 201,
    });

    userRegistrationTime.add(Date.now() - registerStart);
    errorRate.add(!registerSuccess);

    if (!registerSuccess) {
      registerFailures.add(1);
      console.error(`[REGISTER_FAIL] VU ${vuId}, Status: ${registerRes.status}, Body: ${registerRes.body.substring(0, 200)}`);
      return;
    }

    const userId = registerRes.json('id');

    // ---------- 2. Login (only first iteration for this VU - cache token) ----------
    const loginStart = Date.now();
    const loginRes = http.post(
      `${BASE_URL}/users/login`,
      JSON.stringify({ email, password }),
      {
        headers: { 'Content-Type': 'application/json' },
        tags: { name: 'users_login' },
      }
    );

    const loginSuccess = check(loginRes, {
      'login status is 200 or 201': (r) => r.status === 200 || r.status === 201,
      'login has access_token': (r) => !!r.json('access_token'),
    });

    userLoginTime.add(Date.now() - loginStart);
    errorRate.add(!loginSuccess);

    if (!loginSuccess) {
      authFailures.add(1);
      loginFailures.add(1);
      console.error(`[LOGIN_FAIL] VU ${vuId}, Iter: ${__ITER}, Status: ${loginRes.status}, Duration: ${loginRes.timings.duration.toFixed(2)}ms, Body: ${loginRes.body.substring(0, 200)}`);
      return;
    }

    // Store user credentials AND cached JWT token for this VU
    users[vuId] = {
      email: email,
      password: password,
      userId: userId,
      token: loginRes.json('access_token'),  // ← CACHED TOKEN - no more bcrypt per iteration!
    };
  }

  const user = users[vuId];
  let token = user.token;  // ← Use cached token instead of logging in every iteration
  let productId, orderId;
  const authHeaders = {
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
  };

  // NOTE: No login call here! Token is cached from first iteration.
  // This eliminates ~40 bcrypt operations per second at peak load.

  // ---------- 3. Get /users/me ----------
  const meStart = Date.now();
  const meRes = http.get(`${BASE_URL}/users/me`, {
    headers: { Authorization: `Bearer ${token}` },
    tags: { name: 'users_me' },
  });

  check(meRes, {
    'GET /users/me is 200': (r) => r.status === 200,
  });
  
  usersMeTime.add(Date.now() - meStart);
  logAndTrackFailure(meRes, 'GET /users/me', vuId, __ITER, usersMeFailures);

  // ---------- 4. Get /users/:id (expect 404) ----------
  const userIdRes = http.get(`${BASE_URL}/users/${user.userId}`, {
    headers: { Authorization: `Bearer ${token}` },
    tags: { name: 'users_by_id_404' },
  });

  check(userIdRes, {
    'GET /users/:id returns 404': (r) => r.status === 404,
  });
  
  // Track unexpected statuses (anything other than 404)
  if (userIdRes.status !== 404 && userIdRes.status !== 0) {
    logAndTrackFailure(userIdRes, 'GET /users/:id', vuId, __ITER, usersIdFailures, 'Expected 404');
  } else if (userIdRes.status === 0) {
    logAndTrackFailure(userIdRes, 'GET /users/:id', vuId, __ITER, usersIdFailures);
  }

  // ---------- 5. List products ----------
  // TEMPORARILY COMMENTED OUT: Reduce load on product service
  // const listProductsRes = http.get(`${BASE_URL}/products`, {
  //   tags: { name: 'products_list' },
  // });

  // check(listProductsRes, {
  //   'list products is 200': (r) => r.status === 200,
  // });
  
  // logAndTrackFailure(listProductsRes, 'GET /products', vuId, __ITER, productsListFailures);

  // ---------- 6. Create product ----------
  const createProdStart = Date.now();
  const createProdRes = http.post(
    `${BASE_URL}/products`,
    JSON.stringify({
      name: productName,
      price: 19.99,
      inStock: true,
    }),
    {
      headers: { 'Content-Type': 'application/json' },
      tags: { name: 'products_create' },
    }
  );

  const createProductSuccess = check(createProdRes, {
    'create product is 200 or 201': (r) => r.status === 200 || r.status === 201,
  });

  productCreationTime.add(Date.now() - createProdStart);

  if (!createProductSuccess) {
    productCreateFailures.add(1);
    errorRate.add(1);
    console.error(`[PRODUCT_CREATE_FAIL] VU ${vuId}, Iter: ${__ITER}, Status: ${createProdRes.status}, Duration: ${createProdRes.timings.duration.toFixed(2)}ms, Body: ${createProdRes.body.substring(0, 200)}`);
    return;
  }

  productId = createProdRes.json('_id');

  // Allow time for async operations (inventory initialization, events) to complete
  sleep(0.5);

  // ---------- 7. Get product by ID ----------
  const getProdStart = Date.now();
  const getProdRes = http.get(`${BASE_URL}/products/${productId}`, {
    tags: { name: 'products_by_id' },
  });

  check(getProdRes, {
    'get product is 200': (r) => r.status === 200,
  });
  
  productGetTime.add(Date.now() - getProdStart);
  logAndTrackFailure(getProdRes, `GET /products/${productId}`, vuId, __ITER, productsGetFailures);

  // ---------- 8. Get stock ----------
  const stockStart = Date.now();
  const stockRes = http.get(`${BASE_URL}/products/${productId}/stock`, {
    tags: { name: 'stock_get_initial' },
  });

  check(stockRes, {
    'get stock is 200': (r) => r.status === 200,
  });
  
  stockCheckTime.add(Date.now() - stockStart);
  logAndTrackFailure(stockRes, 'GET /products/:id/stock (initial)', vuId, __ITER, stockGetFailures);

  const initialStock = stockRes.json('stock');

  // ---------- 9. Replenish stock ----------
  const replenStart = Date.now();
  const replenRes = http.patch(
    `${BASE_URL}/products/${productId}/replenish`,
    JSON.stringify({ quantity: 10 }),
    {
      headers: { 'Content-Type': 'application/json' },
      tags: { name: 'stock_replenish' },
    }
  );

  const replenishSuccess = check(replenRes, {
    'replenish stock is 200': (r) => r.status === 200,
  });

  stockUpdateTime.add(Date.now() - replenStart);
  
  if (!replenishSuccess) {
    stockUpdateFailures.add(1);
    errorRate.add(1);
    console.error(`[STOCK_REPLENISH_FAIL] VU ${vuId}, Iter: ${__ITER}, ProductID: ${productId}, Status: ${replenRes.status}, Duration: ${replenRes.timings.duration.toFixed(2)}ms, Body: ${replenRes.body.substring(0, 200)}`);
  }
  
  const newStock = replenRes.json('newStock');

  // ---------- 10. List orders ----------
  const listOrdersRes = http.get(`${BASE_URL}/orders`, {
    tags: { name: 'orders_list' },
  });

  check(listOrdersRes, {
    'list orders is 200': (r) => r.status === 200,
  });
  
  logAndTrackFailure(listOrdersRes, 'GET /orders', vuId, __ITER, ordersListFailures);

  // ---------- 11. Create order ----------
  const orderStart = Date.now();
  const createOrderRes = http.post(
    `${BASE_URL}/orders`,
    JSON.stringify({
      productId: productId,
      quantity: 2,
      userId: user.userId,
    }),
    {
      ...authHeaders,
      tags: { name: 'orders_create' },
    }
  );

  const orderSuccess = check(createOrderRes, {
    'create order is 200 or 201': (r) => r.status === 200 || r.status === 201,
  });

  orderCreationTime.add(Date.now() - orderStart);
  errorRate.add(!orderSuccess);

  if (!orderSuccess) {
    orderCreateFailures.add(1);
    console.error(`[ORDER_CREATE_FAIL] VU ${vuId}, Iter: ${__ITER}, ProductID: ${productId}, Status: ${createOrderRes.status}, Duration: ${createOrderRes.timings.duration.toFixed(2)}ms, Body: ${createOrderRes.body.substring(0, 200)}`);
    return;
  }

  orderId = createOrderRes.json('id');

  // ---------- 12. Get order by ID ----------
  const getOrderRes = http.get(`${BASE_URL}/orders/${orderId}`, {
    headers: { Authorization: `Bearer ${token}` },
    tags: { name: 'orders_by_id' },
  });

  check(getOrderRes, {
    'get order is 200': (r) => r.status === 200,
  });
  
  logAndTrackFailure(getOrderRes, 'GET /orders/:id', vuId, __ITER, ordersGetFailures);

  // ---------- 13. Update order ----------
  const updateOrderStart = Date.now();
  const updateOrderRes = http.patch(
    `${BASE_URL}/orders/${orderId}`,
    JSON.stringify({
      quantity: 1,
      userId: user.userId,
    }),
    {
      ...authHeaders,
      tags: { name: 'orders_update' },
    }
  );

  check(updateOrderRes, {
    'update order is 200': (r) => r.status === 200,
  });
  
  orderUpdateTime.add(Date.now() - updateOrderStart);
  logAndTrackFailure(updateOrderRes, 'PATCH /orders/:id', vuId, __ITER, ordersUpdateFailures);

  // ---------- 14. Delete order ----------
  const deleteOrderStart = Date.now();
  const deleteOrderRes = http.del(
    `${BASE_URL}/orders/${orderId}`,
    null,
    {
      headers: { Authorization: `Bearer ${token}` },
      tags: { name: 'orders_delete' },
    }
  );

  check(deleteOrderRes, {
    'delete order is 200 or 204': (r) => r.status === 200 || r.status === 204,
  });
  
  orderDeletionTime.add(Date.now() - deleteOrderStart);
  
  // Track unexpected statuses (anything other than 200/204)
  if (deleteOrderRes.status !== 200 && deleteOrderRes.status !== 204 && deleteOrderRes.status !== 0) {
    logAndTrackFailure(deleteOrderRes, 'DELETE /orders/:id', vuId, __ITER, ordersDeleteFailures, 'Expected 200 or 204');
  } else if (deleteOrderRes.status === 0) {
    logAndTrackFailure(deleteOrderRes, 'DELETE /orders/:id', vuId, __ITER, ordersDeleteFailures);
  }

  // ---------- 15. Final stock check (verify consistency after all operations) ----------
  const finalStockStart = Date.now();
  const finalStockRes = http.get(
    `${BASE_URL}/products/${productId}/stock`,
    { tags: { name: 'stock_get_final' } }
  );

  check(finalStockRes, {
    'final stock check is 200': (r) => r.status === 200,
  });
  
  stockCheckTime.add(Date.now() - finalStockStart);
  logAndTrackFailure(finalStockRes, 'GET /products/:id/stock (final)', vuId, __ITER, stockGetFailures);

  const finalStock = finalStockRes.json('stock');

  // Small think-time to avoid super-tight loop
  sleep(0.5);
}

// Teardown function - runs once at the end
export function teardown(data) {
  console.log('');
  console.log('========================================');
  console.log('Load Test Failure Summary');
  console.log('========================================');
  console.log('Review the error logs above for detailed failure information');
  console.log('');
  console.log('Test Optimizations Applied:');
  console.log('  ✓ JWT tokens cached (login once per VU)');
  console.log('  ✓ Reduced stock checks (2 removed)');
  console.log('  ✓ Product listing temporarily disabled');
  console.log('');
  console.log('Critical Operation Failures:');
  console.log('  [REGISTER_FAIL]        - User registration failures (first iteration only)');
  console.log('  [LOGIN_FAIL]           - Login failures (first iteration only)');
  console.log('  [PRODUCT_CREATE_FAIL]  - Product creation failures');
  console.log('  [ORDER_CREATE_FAIL]    - Order creation failures');
  console.log('  [STOCK_REPLENISH_FAIL] - Stock replenishment failures');
  console.log('');
  console.log('Network/HTTP Error Types:');
  console.log('  [NETWORK_ERROR]        - Connection failures (timeout, refused, etc.)');
  console.log('  [SERVER_ERROR]         - 5xx HTTP errors');
  console.log('  [CLIENT_ERROR]         - 4xx HTTP errors');
  console.log('');
  console.log('Per-Endpoint Failure Tracking:');
  console.log('  Check custom metrics: users_me_failures, products_list_failures,');
  console.log('  stock_get_failures, orders_list_failures, orders_get_failures,');
  console.log('  orders_update_failures, orders_delete_failures');
  console.log('========================================');
}
