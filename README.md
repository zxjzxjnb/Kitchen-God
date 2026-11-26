# 灶王爷 · Kitchen God

[![Kitchen God, a SwiftUI kitchen companion. The welcome screen pairs a Kitchen God print with the Chinese solar term. The kitchen dashboard shows today’s meals.](docs/screenshots/cover.jpg)](docs/screenshots/cover.jpg)

**“今晚吃什么？”** 灶王爷从家里已有的食材出发，帮你想菜、补齐缺料，把晚饭安排到桌上。

Kitchen God is a Chinese-language iOS app for deciding what to cook with the food already at home. Ask the kitchen god for dinner ideas, check what each dish needs, then confirm a plan. A searchable cookbook also works offline.

## From a question to dinner

| What can I make? | How do I cook it? |
| --- | --- |
| [![A dinner suggestion for tomato and eggs shows the servings, cooking time and three eggs to buy.](docs/screenshots/proposal.png)](docs/screenshots/proposal.png) | [![The offline cookbook shows the ingredients, quantities, pantry staples and four cooking steps for tomato and eggs.](docs/screenshots/recipe.png)](docs/screenshots/recipe.png) |
| A proposal for two compares the recipe with the pantry. Here, the tomatoes are on hand and three eggs are missing. Confirming the meal checks the shopping list for anything already on order. | The same recipe opens as a cooking page with the quantities and steps together. You can find it by dish name or ingredient. |

The welcome page pairs a woodcut-style portrait of 灶王爷 with the current solar term. The kitchen dashboard brings the day’s meals, expiring food and hydration into one view. [Welcome screen](docs/screenshots/welcome.png) · [Kitchen dashboard](docs/screenshots/kitchen.png)

All four screens were captured on an iPhone 17 Pro simulator with sample kitchen data. The conversation uses a local demonstration prompt and the app’s recipe and inventory checks.

## Run it

1. Clone this repository and open `Kitchen Manager.xcodeproj` in Xcode. Choose the **Kitchen Manager** scheme and an iPhone simulator running iOS 26.2 or later. The portfolio build was tested with Xcode 26.5.
2. Run the app. Tap **翻开家常菜谱 → 番茄炒蛋** to see the illustrated recipe and compare its ingredients with the sample pantry.
3. For a live conversation, tap **连接模型，开始对话** and enter your API key, model and OpenAI-compatible endpoint. The key is stored in Keychain. Chat sends the relevant kitchen context to the endpoint you choose.

## Inside the app

- **SwiftUI and Observation** connect chat, the meal planner, the pantry, shopping and the budget to a shared kitchen store.
- **Confirmed changes** link a proposed meal to a date and shopping list. Each committed action gets a receipt that can be used to undo it while the relevant records still match.
- **Local storage** keeps kitchen records and conversation history on the device. XCTest covers inventory, recipe evaluation, persistence, confirmation and undo. Run the tests with **Product → Test**.

[Architecture, model configuration and simulator preview options](docs/engineering.md)

The three kitchen illustrations were made with AI image generation. The display type is a subset of Noto Serif SC. [Illustrations, prompts and font credit](docs/artwork.md)
