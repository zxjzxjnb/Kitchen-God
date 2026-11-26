# Kitchen God engineering notes

## Features

- **Chat-first home**: opens on Zao Wangye with a character greeting, a multiline composer, and live model conversations. The offline cookbook is available from the more menu and the unconfigured welcome screen. Starter questions follow the clock and the kitchen (the next meal, food that should be used soon) and send on tap; the first-run screen offers model setup and the offline cookbook.
- **Kitchen overview**: today's meals with the next one in focus, hydration, food that is spoiling (with a shortcut that asks Zao Wangye how to use it), and the current state of the menu, shopping list, inventory, and ledger. The kitchen tab badge counts expired or stale food.
- **Meal planning**: plans breakfast, lunch, dinner, and drinks across a weekly schedule.
- **AI recipe assistant**: generates recipes, recommends dishes from available ingredients, and marks ingredients that need to be purchased.
- **Shopping list**: tracks items, quantities, categories, shopping days, estimated costs, and completed purchases. A typed line such as “鸡蛋 12个” adds an item; low-stock inventory is offered for one-tap restocking.
- **Inventory management**: stores ingredient quantities, units, categories, unit prices, freshness windows, expiration dates, and low-stock thresholds.
- **Alert system**: detects expired items, soon-to-expire items, stale ingredients, and low-stock inventory.
- **Budget tracking**: records monthly budget, purchase transactions, waste costs, and shopping estimates.
- **Local persistence**: saves app state as JSON in the user's Documents directory.

## Tech Stack

- **Language**: Swift
- **UI**: SwiftUI
- **State management**: `@Observable` with environment injection
- **Core store**: `KitchenStore`
- **Chat prototype**: `ChatSession`, persistent conversation state backed by `DietAgentRuntime` with cancellable requests and retry support
- **AI integration**: `AIChefEngine`, using an OpenAI Chat Completions-compatible API
- **Inventory alerts**: `AlertEngine`
- **Local data rules**: `KitchenData` for ingredient categories, unit guesses, name normalization, and estimated prices
- **Secret storage**: API keys are stored in the system Keychain instead of the app's JSON state file
- **Regression tests**: `KitchenManagerTests` XCTest target for core inventory, checkout, meal, and date rules

## Architecture

The app centers on `KitchenStore`, which coordinates the main product flows:

- Loading and saving inventory, shopping, meal planning, budget, hydration, and AI settings.
- Syncing missing recipe ingredients into the shopping list.
- Merging checked shopping items into inventory after checkout.
- Recording purchase transactions and updating the monthly kitchen budget.
- Reversing inventory and budget effects when purchase records are edited or deleted.
- Computing dashboard metrics such as alert count, pending shopping cost, and projected budget remaining.

`AlertEngine` is kept separate from the store so expiration, freshness, and low-stock rules are easier to test and maintain. `AIChefEngine` handles the network request and JSON parsing for recipe generation and inventory-based suggestions.

## Project Structure

```text
Kitchen Manager/
├── README.md
├── Kitchen Manager.xcodeproj/
├── Kitchen ManagerTests/
└── Kitchen Manager/
    ├── Kitchen_ManagerApp.swift
    ├── ContentView.swift
    ├── HomePage.swift
    ├── MealPlanPage.swift
    ├── ShoppingPage.swift
    ├── InventoryPage.swift
    ├── BudgetPage.swift
    ├── KitchenStore.swift
    ├── ChatSession.swift
    ├── DietAgentRuntime.swift
    ├── AgentRuntimeSupport.swift
    ├── DietAgentServices.swift
    ├── ContextBuilder.swift
    ├── AIChefEngine.swift
    ├── AlertEngine.swift
    ├── Models.swift
    ├── KitchenData.swift
    └── Assets.xcassets/
```

## Running the App

1. Open `Kitchen Manager.xcodeproj` from the repository root in Xcode.
2. Select an iOS simulator or a physical device.
3. Build and run the `Kitchen Manager` target.

The deployment target is iOS 26.2. The portfolio build was tested with Xcode 26.5 on an iOS 26.5 simulator.

## AI Configuration

Open Settings from the chat's more menu or the kitchen overview to configure the following fields.

- API key
- Base URL, for example `https://api.openai.com/v1`
- Model name, for example `gpt-4o-mini` or another OpenAI-compatible chat model

`AIChefEngine` appends `/chat/completions` when needed and requests JSON responses so the app can parse dish names, cooking tips, and ingredient lists.

The API key is stored in the system Keychain. Base URL and model settings remain in the app's local JSON state because they are not secrets.

### Conversational household agent

The **灶王爷** tab runs a single on-device orchestrator using the configured remote model. Set an API key, endpoint, model and either **native tool calls** or **structured JSON** in Settings. There is no automatic provider or model fallback. Relevant kitchen data and household preferences are sent to that endpoint.

- `DietAgentRuntime` is the turn orchestrator. It uses configurable call, history, evaluation, message size and turn duration limits, exposes progress, cancellation, retry, proposals and confirmation states, and never owns provider networking.
- `AgentHarness` is the model boundary contract. It defines 灶王爷's persona, the recipe provenance policy, the tool allowlist, and a compact reply schema (`headline/body/bullets/nextAction`). The model cannot add tools at runtime, claim a model draft is an external source, or bypass local meal evaluation.
- `AgentPersona` is 灶王爷's voice: identity and folklore, tone rules (where the character may show and when to stay plain), boundaries for health, food safety, fortune-telling and off-topic requests, and few-shot replies. It ranks below the harness rules. `FolkCalendar` computes the lunar date, solar terms and festivals on-device and feeds the relevant customs into the prompt. Chat uses the full persona; the recipe assistant uses the short `AgentHarness.modulePrompt`.
- `AgentModelTransport` and `AgentResponseParser` form the provider boundary. Native tool calls and structured JSON use the same parser, including content-part responses, object or string arguments, code fences, and provider error payloads. `ModelClient` is the default OpenAI-compatible transport and is injectable for replay/tests; the recipe assistant shares the same response parser.
- `ContextBuilder` rebuilds current facts, limits default menu context to ±7 days, and pages inventory and shopping independently in batches of 60 and reports expiry alerts for the current inventory page. The model can query a specific date or ingredient without receiving the whole archive.
- `ToolRegistry` is backed by a closed `AgentToolName` set and exposes queries, meal evaluation and preparing a user confirmation card. Kitchen mutations remain behind `ActionExecutor`, which validates a state fingerprint and persists an atomic receipt.
- `MealBalanceService` checks recorded exclusions, food categories, recent repetition, missing ingredients and rough costs. Budget overrun is shown as a warning and remains a user decision; it does not block arranging or buying food. It does not calculate nutritional intake or precise nutrients. Unknown categories and incompatible units remain visible. Ingredient identity uses normalized exact matching for quantity operations.
- `RecipeLibrary` holds the app's reviewed home recipes. The agent finds them with `search_recipes` and `get_recipe` and references them by `recipeID`; the app fills in ingredients, pantry staples and steps, scales them to the servings, and assigns `curated` provenance. Pantry staples (seasonings, aromatics, rice and noodles) are listed but not checked against inventory. Settings → **允许模型草案** restricts both chat and the recipe assistant to library recipes; the recipe assistant also checks the library before calling the model.
- The app assigns `model_draft` to model-generated recipes and to any dish it cannot reproduce from the library; model-supplied `source` fields are ignored. Meal evaluation returns a proposal ID and distinguishes checked ingredients, missing information, and exclusion conflicts. A change references an evaluated proposal by ID.
- `ActionExecutor` atomically persists kitchen changes with operation receipts. A stable turn ID prevents duplicate execution on retry/restart. Undo refuses if intervening kitchen edits conflict; it never silently overwrites later edits. The device keeps a bounded recent receipt history so repeated agent use cannot grow the archive without limit.
- Chat proposals for kitchen changes go through a confirmation card. Users can confirm with its button or an exact confirmation command. The card binds approval to the prepared change, and transaction snapshots stay on the device. Undo uses a receipt button or an exact local command such as “撤销刚才”; retrying the same undo returns its original result.
- Settings includes an editable household profile. A chat profile update changes only the supplied fields and highlights removed exclusions before confirmation.

Example: ask “今晚两个人吃，半小时做好，先用菠菜”, revise a candidate, then say “安排今晚，缺的加入购物清单”. After confirming the change, the kitchen tab shows saved dishes, servings and recipe details. Marking a meal complete deducts available, non-expired inventory once; undo restores only actual deductions.

A checked proposal card also has an **安排** menu for the next few meals; it prepares the same confirmation card without typing. The legacy **厨房 → 菜单 → 选菜** assistant now uses the same local proposal validation and confirmation path before saving a meal or shopping items. A planned meal with a recipe opens as a cooking sheet (ingredients, shortages, steps).

The **厨房 → 菜单 → 选菜** assistant remains available. Debug builds read launch environment variables for simulator layout review; production chat uses the runtime:

- `KITCHEN_CHAT_PREVIEW`: `conversation`, `waiting`, `failure`, `longReply` (scripted demo), or `proposal`, `pending` (live proposal and confirmation cards from the recipe library).
- `KITCHEN_START_ROUTE`: `kitchen`, `mealPlan`, `shopping`, `inventory`, `budget`.
- `KITCHEN_REVIEW_SHEET`: `mealDetail`, `settings`. `KITCHEN_REVIEW_CONNECTED`: show the welcome page as if a model were configured.

### Persistence and migration

Kitchen records, household profile, structured multi-dish entries, actual completion deductions and receipts share the atomic `kitchen_data.json` archive. Legacy archives are copied to `kitchen_data.pre-agent.json` before migration. Old single-dish menus retain their titles, ingredients and completion flags; unknown servings remain unset. Legacy completed meals without a deduction record cannot have their historical consumption reconstructed.

Messages, draft proposals and pending confirmations use a separate `kitchen_chat.json` archive. New conversation saves the previous conversation and starts a separate one. The chat menu offers **历史对话** for title search, resume, rename and deletion, plus **饮食记忆** for viewing, editing, removing individual preferences or clearing the profile. Deleting a conversation preserves kitchen records and long-term preferences. Legacy single-conversation archives are backed up before conversion to the conversation library. A restored confirmation is checked against current kitchen state before execution.

### Validation

`DietAgentTests` uses injected model responses and persistence failures to verify tool transports, response parsing, independent context pagination, call limits, authorization, cancellation, atomic rollback, restart idempotency, undo conflicts, shopping deduplication, checkout, migration and actual inventory restoration. Live model quality and latency require separate evaluation with the user's configured provider; the deterministic tests do not establish these properties.

## Data Persistence

On first launch, the app loads sample inventory, shopping, meal planning, and budget data. User changes are saved automatically to:

```text
~/Documents/kitchen_data.json
```

The saved state includes inventory items, shopping list state, weekly meal plans, budget records, hydration records, and non-secret AI settings. API keys are not written to this JSON file.

Unreadable saved data is preserved as a timestamped `kitchen_data.corrupt-*.json` backup before the app falls back to sample data. Writes use atomic replacement.
