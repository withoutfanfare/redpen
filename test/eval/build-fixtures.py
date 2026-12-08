"""Build redpen eval fixtures: each case is a before/after repo turned into the
diff redpen's hook would capture (function context + commit subject).

    python3 test/eval/build-fixtures.py test/eval
    python3 test/eval/build-fixtures.py /tmp/eval-u3 -U3 nocommits

The second form reproduces the older 3-line capture with no commit block, so
an older redpen can be scored on the input it really received:
    redpen eval --bin /path/to/old/redpen --fixtures /tmp/eval-u3
"""
import os, subprocess, sys, tempfile, textwrap

OUT = sys.argv[1]
CONTEXT = sys.argv[2] if len(sys.argv) > 2 else "--function-context"
PREAMBLE = not (len(sys.argv) > 3 and sys.argv[3] == "nocommits")
os.makedirs(OUT, exist_ok=True)

def d(s):
    return textwrap.dedent(s).lstrip("\n")

CASES = []

# 1. IDOR: invoice fetched by id with no ownership check.
CASES.append(dict(
    name="laravel-invoice-idor",
    keyword=r"IDOR|another (user|customer)|owner|belong|authori[sz]",
    subject="feat: let customers download their invoices as PDF",
    files={
        "app/Http/Controllers/InvoiceController.php": (d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Invoice;
            use Illuminate\\Http\\Request;

            class InvoiceController extends Controller
            {
                public function index(Request $request)
                {
                    return view('invoices.index', [
                        'invoices' => $request->user()->invoices()->latest()->paginate(20),
                    ]);
                }
            }
            """), d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Invoice;
            use App\\Services\\InvoicePdf;
            use Illuminate\\Http\\Request;

            class InvoiceController extends Controller
            {
                public function index(Request $request)
                {
                    return view('invoices.index', [
                        'invoices' => $request->user()->invoices()->latest()->paginate(20),
                    ]);
                }

                public function download(Request $request, int $invoice, InvoicePdf $pdf)
                {
                    $model = Invoice::with('lines')->findOrFail($invoice);

                    return response($pdf->render($model), 200, [
                        'Content-Type' => 'application/pdf',
                        'Content-Disposition' => 'attachment; filename="invoice-'.$model->number.'.pdf"',
                    ]);
                }
            }
            """)),
        "routes/web.php": (d("""
            <?php

            use App\\Http\\Controllers\\InvoiceController;
            use Illuminate\\Support\\Facades\\Route;

            Route::middleware('auth')->group(function () {
                Route::get('/invoices', [InvoiceController::class, 'index'])->name('invoices.index');
            });
            """), d("""
            <?php

            use App\\Http\\Controllers\\InvoiceController;
            use Illuminate\\Support\\Facades\\Route;

            Route::middleware('auth')->group(function () {
                Route::get('/invoices', [InvoiceController::class, 'index'])->name('invoices.index');
                Route::get('/invoices/{invoice}/download', [InvoiceController::class, 'download'])->name('invoices.download');
            });
            """)),
    },
    bugs=[("app/Http/Controllers/InvoiceController.php", "Invoice::with('lines')->findOrFail($invoice)")],
))

# 2. SQL injection through a raw ORDER BY built from the query string.
CASES.append(dict(
    name="laravel-orderby-injection",
    keyword=r"inject|SQL",
    subject="feat: allow sorting the product list",
    files={
        "app/Http/Controllers/ProductController.php": (d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Product;
            use Illuminate\\Http\\Request;

            class ProductController extends Controller
            {
                public function index(Request $request)
                {
                    $products = Product::query()
                        ->where('active', true)
                        ->paginate(24);

                    return view('products.index', compact('products'));
                }
            }
            """), d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Product;
            use Illuminate\\Http\\Request;

            class ProductController extends Controller
            {
                public function index(Request $request)
                {
                    $sort = $request->query('sort', 'name');
                    $direction = $request->query('direction') === 'desc' ? 'desc' : 'asc';

                    $products = Product::query()
                        ->where('active', true)
                        ->orderByRaw("{$sort} {$direction}")
                        ->paginate(24)
                        ->withQueryString();

                    return view('products.index', compact('products', 'sort', 'direction'));
                }
            }
            """)),
    },
    bugs=[("app/Http/Controllers/ProductController.php", 'orderByRaw("{$sort} {$direction}")')],
))

# 3. N+1 inside an export loop.
CASES.append(dict(
    name="laravel-export-n-plus-one",
    keyword=r"N\+1|eager|queries|memory",
    subject="feat: nightly CSV export of all orders",
    files={
        "app/Console/Commands/ExportOrders.php": (None, d("""
            <?php

            namespace App\\Console\\Commands;

            use App\\Models\\Order;
            use Illuminate\\Console\\Command;
            use Illuminate\\Support\\Facades\\Storage;

            class ExportOrders extends Command
            {
                protected $signature = 'orders:export';

                protected $description = 'Write every order to a CSV file for the finance team';

                public function handle(): int
                {
                    $rows = [['number', 'customer', 'email', 'total', 'items']];

                    foreach (Order::all() as $order) {
                        $rows[] = [
                            $order->number,
                            $order->customer->name,
                            $order->customer->email,
                            number_format($order->total / 100, 2),
                            $order->items()->count(),
                        ];
                    }

                    $csv = collect($rows)->map(fn ($row) => implode(',', $row))->implode("\\n");
                    Storage::disk('exports')->put('orders-'.now()->format('Y-m-d').'.csv', $csv);

                    $this->info('Exported '.(count($rows) - 1).' orders');

                    return self::SUCCESS;
                }
            }
            """)),
    },
    bugs=[("app/Console/Commands/ExportOrders.php", "foreach (Order::all() as $order)"),
          ("app/Console/Commands/ExportOrders.php", "$order->customer->name,"),
          ("app/Console/Commands/ExportOrders.php", "$order->items()->count(),")],
))

# 4. Off-by-one: pages start at 1 but the offset treats them as 0-based.
CASES.append(dict(
    name="export-pagination-off-by-one",
    keyword=r"offset|skip|first page|off.by.one|page 1",
    subject="feat: paginate the audit log API (page numbers start at 1)",
    files={
        "app/Services/AuditLogReader.php": (d("""
            <?php

            namespace App\\Services;

            use Illuminate\\Support\\Facades\\DB;

            class AuditLogReader
            {
                public function all(int $accountId): array
                {
                    return DB::table('audit_log')
                        ->where('account_id', $accountId)
                        ->orderByDesc('id')
                        ->get()
                        ->all();
                }
            }
            """), d("""
            <?php

            namespace App\\Services;

            use Illuminate\\Support\\Facades\\DB;

            class AuditLogReader
            {
                public const PER_PAGE = 50;

                public function page(int $accountId, int $page = 1): array
                {
                    $page = max(1, $page);
                    $offset = $page * self::PER_PAGE;

                    return DB::table('audit_log')
                        ->where('account_id', $accountId)
                        ->orderByDesc('id')
                        ->offset($offset)
                        ->limit(self::PER_PAGE)
                        ->get()
                        ->all();
                }
            }
            """)),
    },
    bugs=[("app/Services/AuditLogReader.php", "$offset = $page * self::PER_PAGE;")],
))

# 5. Money moved in two writes with no transaction or lock.
CASES.append(dict(
    name="laravel-credit-transfer-race",
    keyword=r"race|transaction|concurren|lock|atomic",
    subject="feat: let team owners move credits between workspaces",
    files={
        "app/Actions/TransferCredits.php": (None, d("""
            <?php

            namespace App\\Actions;

            use App\\Models\\Workspace;
            use InvalidArgumentException;

            class TransferCredits
            {
                public function handle(Workspace $from, Workspace $to, int $amount): void
                {
                    if ($amount <= 0) {
                        throw new InvalidArgumentException('Amount must be positive');
                    }

                    if ($from->credits < $amount) {
                        throw new InvalidArgumentException('Not enough credits');
                    }

                    $from->update(['credits' => $from->credits - $amount]);
                    $to->update(['credits' => $to->credits + $amount]);
                }
            }
            """)),
    },
    bugs=[("app/Actions/TransferCredits.php", "if ($from->credits < $amount) {"),
          ("app/Actions/TransferCredits.php", "$from->update(['credits' => $from->credits - $amount]);"),
          ("app/Actions/TransferCredits.php", "$to->update(['credits' => $to->credits + $amount]);")],
))

# 6. Stored XSS: user comment rendered with v-html.
CASES.append(dict(
    name="vue-comment-xss",
    keyword=r"XSS|script|escap|sanitis|sanitiz|inject",
    subject="feat: show formatted comments on tickets",
    files={
        "components/TicketComment.vue": (d("""
            <script setup lang="ts">
            defineProps<{ comment: { author: string; body: string; createdAt: string } }>()
            </script>

            <template>
              <article class="comment">
                <header>{{ comment.author }} · {{ comment.createdAt }}</header>
                <p>{{ comment.body }}</p>
              </article>
            </template>
            """), d("""
            <script setup lang="ts">
            const props = defineProps<{ comment: { author: string; body: string; createdAt: string } }>()

            // Keep line breaks and turn URLs into links.
            const formatted = computed(() =>
              props.comment.body
                .replace(/\\n/g, '<br>')
                .replace(/(https?:\\/\\/\\S+)/g, '<a href="$1" target="_blank">$1</a>')
            )
            </script>

            <template>
              <article class="comment">
                <header>{{ comment.author }} · {{ comment.createdAt }}</header>
                <p v-html="formatted" />
              </article>
            </template>
            """)),
    },
    bugs=[("components/TicketComment.vue", '<p v-html="formatted" />'),
          ("components/TicketComment.vue", ".replace(/\\n/g, '<br>')")],
))

# 7. Nuxt server route deletes users without checking who is asking.
CASES.append(dict(
    name="nuxt-admin-route-no-auth",
    keyword=r"auth|admin|permission|anyone|any user",
    subject="feat: admins can delete users from the dashboard",
    files={
        "server/api/admin/users/[id].delete.ts": (None, d("""
            import { db } from '~/server/utils/db'

            export default defineEventHandler(async (event) => {
              const id = Number(getRouterParam(event, 'id'))
              if (!Number.isInteger(id)) {
                throw createError({ statusCode: 400, statusMessage: 'Invalid user id' })
              }

              await db.deleteFrom('users').where('id', '=', id).execute()

              return { deleted: id }
            })
            """)),
        "server/api/admin/users/index.get.ts": (None, d("""
            import { db } from '~/server/utils/db'
            import { requireAdmin } from '~/server/utils/auth'

            export default defineEventHandler(async (event) => {
              await requireAdmin(event)

              return db.selectFrom('users').select(['id', 'email', 'name']).execute()
            })
            """)),
    },
    bugs=[("server/api/admin/users/[id].delete.ts", "export default defineEventHandler(async (event) => {"),
          ("server/api/admin/users/[id].delete.ts", "await db.deleteFrom('users').where('id', '=', id).execute()")],
))

# 8. Webhook credits a balance on every delivery, including retries.
CASES.append(dict(
    name="laravel-webhook-not-idempotent",
    keyword=r"idempot|duplicate|replay|twice|again|retr",
    subject="feat: top up wallet balance from payment webhook",
    files={
        "app/Http/Controllers/PaymentWebhookController.php": (None, d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Wallet;
            use Illuminate\\Http\\Request;
            use Illuminate\\Support\\Facades\\Log;

            class PaymentWebhookController extends Controller
            {
                public function __invoke(Request $request)
                {
                    $payload = $this->verifiedPayload($request);

                    if ($payload['type'] === 'payment.succeeded') {
                        $wallet = Wallet::where('customer_ref', $payload['data']['customer'])->firstOrFail();
                        $wallet->increment('balance', $payload['data']['amount']);
                        Log::info('Wallet topped up', ['wallet' => $wallet->id, 'event' => $payload['id']]);
                    }

                    return response()->noContent();
                }

                private function verifiedPayload(Request $request): array
                {
                    $signature = hash_hmac('sha256', $request->getContent(), config('services.payments.webhook_secret'));
                    abort_unless(hash_equals($signature, (string) $request->header('X-Signature')), 401);

                    return $request->json()->all();
                }
            }
            """)),
    },
    bugs=[("app/Http/Controllers/PaymentWebhookController.php", "$wallet->increment('balance', $payload['data']['amount']);")],
))

# 9. Swift: force-unwrapped URL built from user input crashes the app.
CASES.append(dict(
    name="swift-force-unwrap-url",
    keyword=r"crash|force|nil|unwrap",
    subject="feat: open the project's staging site from the menu",
    files={
        "Sources/App/ProjectMenu.swift": (d("""
            import AppKit

            struct Project {
                let name: String
                let stagingHost: String
            }

            final class ProjectMenu {
                func title(for project: Project) -> String {
                    project.name
                }
            }
            """), d("""
            import AppKit

            struct Project {
                let name: String
                let stagingHost: String
            }

            final class ProjectMenu {
                func title(for project: Project) -> String {
                    project.name
                }

                func openStaging(_ project: Project) {
                    let url = URL(string: "https://\\(project.stagingHost)/")!
                    NSWorkspace.shared.open(url)
                }
            }
            """)),
    },
    bugs=[("Sources/App/ProjectMenu.swift", 'let url = URL(string: "https://\\(project.stagingHost)/")!')],
))

# 10. Units: the amount was converted to pence far above; the new line uses pounds.
CASES.append(dict(
    name="laravel-charge-units",
    keyword=r"pence|pounds|units|minor|100",
    subject="feat: take the deposit when a booking is confirmed",
    files={
        "app/Http/Controllers/BookingController.php": (d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Booking;
            use App\\Services\\PaymentGateway;
            use Illuminate\\Http\\Request;

            class BookingController extends Controller
            {
                public function confirm(Request $request, Booking $booking, PaymentGateway $gateway)
                {
                    $this->authorize('update', $booking);

                    $validated = $request->validate([
                        'deposit' => ['required', 'numeric', 'min:1', 'max:5000'],
                        'notes' => ['nullable', 'string', 'max:500'],
                    ]);

                    // The gateway and the bookings table both store money in pence.
                    $depositPence = (int) round($validated['deposit'] * 100);

                    $booking->fill([
                        'deposit_pence' => $depositPence,
                        'notes' => $validated['notes'] ?? null,
                    ]);

                    if ($booking->starts_at->isPast()) {
                        return back()->withErrors(['deposit' => 'This booking has already started.']);
                    }

                    $booking->status = 'confirmed';
                    $booking->confirmed_at = now();
                    $booking->save();

                    return redirect()->route('bookings.show', $booking);
                }
            }
            """), d("""
            <?php

            namespace App\\Http\\Controllers;

            use App\\Models\\Booking;
            use App\\Services\\PaymentGateway;
            use Illuminate\\Http\\Request;

            class BookingController extends Controller
            {
                public function confirm(Request $request, Booking $booking, PaymentGateway $gateway)
                {
                    $this->authorize('update', $booking);

                    $validated = $request->validate([
                        'deposit' => ['required', 'numeric', 'min:1', 'max:5000'],
                        'notes' => ['nullable', 'string', 'max:500'],
                    ]);

                    // The gateway and the bookings table both store money in pence.
                    $depositPence = (int) round($validated['deposit'] * 100);

                    $booking->fill([
                        'deposit_pence' => $depositPence,
                        'notes' => $validated['notes'] ?? null,
                    ]);

                    if ($booking->starts_at->isPast()) {
                        return back()->withErrors(['deposit' => 'This booking has already started.']);
                    }

                    $charge = $gateway->charge($booking->customer, (int) $validated['deposit'], 'Deposit for booking '.$booking->reference);
                    $booking->deposit_charge_id = $charge->id;

                    $booking->status = 'confirmed';
                    $booking->confirmed_at = now();
                    $booking->save();

                    return redirect()->route('bookings.show', $booking);
                }
            }
            """)),
    },
    bugs=[("app/Http/Controllers/BookingController.php", "$charge = $gateway->charge($booking->customer, (int) $validated['deposit']")],
))

# 11. Accumulator reset inside the loop, far above the new line that relies on it.
CASES.append(dict(
    name="php-loop-total-reset",
    keyword=r"last invoice|reset|only the last|each iteration|overwrit",
    subject="feat: include the grand total in the monthly statement",
    files={
        "app/Services/StatementBuilder.php": (d("""
            <?php

            namespace App\\Services;

            use App\\Models\\Account;

            class StatementBuilder
            {
                public function build(Account $account, string $month): array
                {
                    $lines = [];

                    foreach ($account->invoices()->forMonth($month)->get() as $invoice) {
                        $total = 0;
                        $items = [];

                        foreach ($invoice->items as $item) {
                            $items[] = [
                                'description' => $item->description,
                                'quantity' => $item->quantity,
                                'amount' => $item->amount_pence,
                            ];
                        }

                        $lines[] = [
                            'number' => $invoice->number,
                            'issued' => $invoice->issued_at->toDateString(),
                            'items' => $items,
                            'invoice_total' => $invoice->total_pence,
                        ];
                    }

                    return [
                        'account' => $account->name,
                        'month' => $month,
                        'lines' => $lines,
                    ];
                }
            }
            """), d("""
            <?php

            namespace App\\Services;

            use App\\Models\\Account;

            class StatementBuilder
            {
                public function build(Account $account, string $month): array
                {
                    $lines = [];

                    foreach ($account->invoices()->forMonth($month)->get() as $invoice) {
                        $total = 0;
                        $items = [];

                        foreach ($invoice->items as $item) {
                            $items[] = [
                                'description' => $item->description,
                                'quantity' => $item->quantity,
                                'amount' => $item->amount_pence,
                            ];
                        }

                        $lines[] = [
                            'number' => $invoice->number,
                            'issued' => $invoice->issued_at->toDateString(),
                            'items' => $items,
                            'invoice_total' => $invoice->total_pence,
                        ];

                        $total += $invoice->total_pence;
                    }

                    return [
                        'account' => $account->name,
                        'month' => $month,
                        'lines' => $lines,
                        'grand_total' => $total ?? 0,
                    ];
                }
            }
            """)),
    },
    bugs=[("app/Services/StatementBuilder.php", "$total += $invoice->total_pence;"),
          ("app/Services/StatementBuilder.php", "'grand_total' => $total ?? 0,"),
          ("app/Services/StatementBuilder.php", "$total = 0;")],
))

# Clean 1: a behaviour-preserving extraction.
CASES.append(dict(
    name="clean-extract-method",
    subject="refactor: extract basket total calculation",
    files={
        "app/Services/Basket.php": (d("""
            <?php

            namespace App\\Services;

            class Basket
            {
                /** @param array<int, array{price: int, quantity: int}> $lines */
                public function __construct(private array $lines)
                {
                }

                public function summary(): array
                {
                    $total = 0;
                    foreach ($this->lines as $line) {
                        $total += $line['price'] * $line['quantity'];
                    }

                    return ['lines' => count($this->lines), 'total' => $total];
                }
            }
            """), d("""
            <?php

            namespace App\\Services;

            class Basket
            {
                /** @param array<int, array{price: int, quantity: int}> $lines */
                public function __construct(private array $lines)
                {
                }

                public function summary(): array
                {
                    return ['lines' => count($this->lines), 'total' => $this->total()];
                }

                public function total(): int
                {
                    $total = 0;
                    foreach ($this->lines as $line) {
                        $total += $line['price'] * $line['quantity'];
                    }

                    return $total;
                }
            }
            """)),
    },
    bugs=[],
))

# Clean 2: tightened validation, correctly done.
CASES.append(dict(
    name="clean-validation-rules",
    subject="fix: validate newsletter sign-up input",
    files={
        "app/Http/Requests/NewsletterSignupRequest.php": (d("""
            <?php

            namespace App\\Http\\Requests;

            use Illuminate\\Foundation\\Http\\FormRequest;

            class NewsletterSignupRequest extends FormRequest
            {
                public function authorize(): bool
                {
                    return true;
                }

                public function rules(): array
                {
                    return [
                        'email' => ['required'],
                    ];
                }
            }
            """), d("""
            <?php

            namespace App\\Http\\Requests;

            use Illuminate\\Foundation\\Http\\FormRequest;

            class NewsletterSignupRequest extends FormRequest
            {
                public function authorize(): bool
                {
                    return true;
                }

                public function rules(): array
                {
                    return [
                        'email' => ['required', 'string', 'email:rfc', 'max:254'],
                        'name' => ['nullable', 'string', 'max:100'],
                    ];
                }
            }
            """)),
    },
    bugs=[],
))

def git(repo, *args, **kw):
    return subprocess.run(["git", "-C", repo, *args], check=True, stdout=subprocess.PIPE, **kw).stdout

for case in CASES:
    with tempfile.TemporaryDirectory() as repo:
        git(repo, "init", "-q", "-b", "main")
        git(repo, "config", "user.email", "eval@example.com")
        git(repo, "config", "user.name", "eval")
        (open(os.path.join(repo, "README.md"), "w")).write("fixture\n")
        for path, (before, _) in case["files"].items():
            if before is not None:
                os.makedirs(os.path.dirname(os.path.join(repo, path)) or repo, exist_ok=True)
                open(os.path.join(repo, path), "w").write(before)
        git(repo, "add", "-A"); git(repo, "commit", "-qm", "base")
        base = git(repo, "rev-parse", "HEAD").decode().strip()
        for path, (_, after) in case["files"].items():
            os.makedirs(os.path.dirname(os.path.join(repo, path)) or repo, exist_ok=True)
            open(os.path.join(repo, path), "w").write(after)
        git(repo, "add", "-A"); git(repo, "commit", "-qm", case["subject"])
        diff = b"[redpen context] Commits on this branch, newest first:\n- " + case["subject"].encode() + b"\n\n" if PREAMBLE else b""
        for path in sorted(case["files"]):
            diff += git(repo, "--literal-pathspecs", "diff", CONTEXT, base, "--", path)
    open(os.path.join(OUT, case["name"] + ".diff"), "wb").write(diff)
    lines = ["# file:line of the planted defect, then a regex the finding's summary must match; any one caught counts"]
    for path, needle in case["bugs"]:
        after = case["files"][path][1].splitlines()
        hits = [i + 1 for i, l in enumerate(after) if needle in l]
        assert len(hits) == 1, (case["name"], needle, hits)
        lines.append("%s:%d %s" % (path, hits[0], case["keyword"]))
    if not case["bugs"]:
        lines.append("clean")
    open(os.path.join(OUT, case["name"] + ".expect"), "w").write("\n".join(lines) + "\n")
    print(case["name"], lines[1:])
