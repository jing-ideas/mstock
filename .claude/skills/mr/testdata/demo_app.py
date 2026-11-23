"""截圖工具自我測試用的示範頁面。全部是寫死的假資料，與任何真實行情無關。

用網址參數 case 切換情境：
    after   預設。有「量比」卡片的完整頁面
    before  沒有「量比」卡片，代表功能還沒做
    broken  故意丟出例外
    slow    等三秒才出現內容
"""

import time

import pandas as pd
import plotly.graph_objects as go
import streamlit as st

st.set_page_config(page_title="示範看板", layout="wide")
case = st.query_params.get("case", "after")

if case == "broken":
    raise ValueError("示範錯誤：故意讓頁面壞掉")
if case == "slow":
    time.sleep(3)
    st.write("慢慢出現")
    st.stop()

dates = pd.date_range("2026-01-05", periods=7, freq="B")
closes = [100.0, 102.0, 101.0, 105.0, 107.0, 106.0, 110.0]

st.title("個股：NVDA（示範資料）")
st.caption("資料來源：寫死的示範資料，不是真實行情。這一頁只用來測試截圖流程。")

cards = st.columns(3)
cards[0].metric("收盤", "110.00", "+3.77%")
cards[1].metric("異常倍數", "2.4 倍")
if case == "after":
    cards[2].metric("量比", "1.8")

figure = go.Figure(go.Scatter(x=dates, y=closes, mode="lines+markers", name="收盤"))
figure.update_layout(title="收盤價", height=360, margin={"l": 20, "r": 20, "t": 40, "b": 20})
st.plotly_chart(figure)

st.subheader("每日收盤")
st.table(pd.DataFrame({"日期": dates.strftime("%Y-%m-%d"), "收盤": closes}))

st.subheader("信號紀錄")
for number in range(1, 26):
    st.write(f"第 {number} 筆示範信號")
st.subheader("頁尾標記")
