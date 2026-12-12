function renderDailyTransactionGraph(graph, counts, days, color = '#1765d5') {
    counts.replaceChildren();
    var context = graph.getContext('2d');
    var max = Math.max(1, ...days.map(function (day) { return day.count; }));
    var dateLabel = new Intl.DateTimeFormat('en-PH', { month: 'numeric', day: 'numeric', timeZone: 'UTC' });
    var points = days.map(function (day, index) {
      var item = document.createElement('li');
      var time = document.createElement('time');
      time.dateTime = day.txnDate;
      time.textContent = dateLabel.format(new Date(day.txnDate + 'T00:00:00Z'));
      var value = document.createElement('strong');
      value.textContent = day.count.toLocaleString();
      item.append(time, value);
      counts.appendChild(item);
      return [(index + .5) * graph.width / days.length, 190 - day.count / max * 180];
    });

    if (context) {
      context.clearRect(0, 0, graph.width, graph.height);
      var area = context.createLinearGradient(0, 10, 0, 190);
      area.addColorStop(0, 'rgba(23, 101, 213, .30)');
      area.addColorStop(1, 'rgba(23, 101, 213, 0)');
      context.beginPath();
      context.moveTo(points[0][0], 190);
      points.forEach(function (point) { context.lineTo(...point); });
      context.lineTo(points[points.length - 1][0], 190);
      context.closePath();
      context.fillStyle = area;
      context.fill();
      context.strokeStyle = '#dce5ef';
      [10, 100, 190].forEach(function (y) {
        context.beginPath();
        context.moveTo(0, y);
        context.lineTo(graph.width, y);
        context.stroke();
      });
      context.beginPath();
      points.forEach(function (point, index) {
        if (index === 0) context.moveTo(...point);
        else context.lineTo(...point);
      });
      context.strokeStyle = color;
      context.lineWidth = 4;
      context.stroke();
      context.fillStyle = color;
      points.forEach(function (point) {
        context.beginPath();
        context.arc(point[0], point[1], 6, 0, Math.PI * 2);
        context.fill();
      });
    }
}
